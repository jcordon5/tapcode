#!/usr/bin/env python3
"""tapcode: start, resume and stop Claude Code Remote Control chats from your phone.

One tap = a new tmux window running `claude --remote-control` in the project folder
(or `--resume` for a previous chat). Python standard library only.

Secure by design: it only listens on the Tailscale IP and only accepts connections that
arrive over Tailscale from ANOTHER device. There is no option to listen anywhere else.
"""
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

VERSION = '0.1.0'
HOME = Path.home()
CONF = Path(os.environ.get('TAPCODE_CONF', HOME / '.config' / 'tapcode'))
CLAUDE_DIR = HOME / '.claude'
STATIC = Path(__file__).resolve().parent / 'static'
COOKIE = 'tapcode'
COOKIE_DAYS = 90
NAME_RE = re.compile(r'^[a-z0-9][a-z0-9._-]{0,40}$')
UUID_RE = re.compile(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
PERMISSION_MODES = {'', 'default', 'acceptEdits', 'auto', 'plan', 'dontAsk', 'bypassPermissions'}
TAILNET_V4 = ipaddress.ip_network('100.64.0.0/10')
# Headers added by proxies and tunnels (nginx, Caddy, Cloudflare, ngrok, Tailscale Funnel…)
PROXY_HEADERS = ('X-Forwarded-For', 'X-Forwarded-Host', 'Forwarded', 'X-Real-IP', 'CF-Connecting-IP',
                 'True-Client-IP', 'Tailscale-Funnel-Request', 'Via')


# ── Config ──────────────────────────────────────────────────────────────────

def load_config() -> dict:
    try:
        c = json.loads((CONF / 'config.json').read_text())
    except (OSError, ValueError):
        sys.exit(f'Missing {CONF}/config.json: run install.sh')
    base = Path(os.path.expanduser(c.get('base_dir', '~/projects'))).resolve()
    if not base.is_dir():
        sys.exit(f'Base folder does not exist: {base}')
    mode = c.get('permission_mode', '')
    if mode not in PERMISSION_MODES:
        sys.exit(f'Invalid permission_mode: {mode}')
    return {
        'base': base,
        'tmux_session': re.sub(r'[^A-Za-z0-9_-]', '', c.get('tmux_session', 'claude')) or 'claude',
        'port': int(c.get('port', 8790)),
        'permission_mode': mode,
        'claude': c.get('claude') or shutil.which('claude') or str(HOME / '.local' / 'bin' / 'claude'),
        'tmux': shutil.which('tmux') or '/usr/bin/tmux',
    }


CFG = {}


def tailscale_ip():
    """This machine's Tailscale IP, or None if Tailscale is not connected."""
    try:
        out = subprocess.run(['tailscale', 'ip', '-4'], capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    for line in out.split():
        try:
            ip = ipaddress.ip_address(line.strip())
        except ValueError:
            continue
        if ip in TAILNET_V4:
            return str(ip)
    return None


# ── PIN and cookie ─────────────────────────────────────────────────────────

def _secret() -> bytes:
    f = CONF / 'secret'
    if not f.exists():
        f.write_bytes(secrets.token_bytes(32))
        f.chmod(0o600)
    return f.read_bytes()


def check_pin(pin: str) -> bool:
    try:
        salt_hex, h = (CONF / 'pin.hash').read_text().strip().split(':')
    except (OSError, ValueError):
        return False
    calc = hashlib.pbkdf2_hmac('sha256', pin.encode(), bytes.fromhex(salt_hex), 200_000).hex()
    return hmac.compare_digest(calc, h)


def make_cookie() -> str:
    exp = str(int(time.time()) + COOKIE_DAYS * 86400)
    return f"{exp}.{hmac.new(_secret(), exp.encode(), 'sha256').hexdigest()}"


def valid_cookie(val: str) -> bool:
    try:
        exp, sig = val.split('.')
        good = hmac.new(_secret(), exp.encode(), 'sha256').hexdigest()
        return hmac.compare_digest(sig, good) and int(exp) > time.time()
    except ValueError:
        return False


_fails = {'n': 0, 'until': 0.0}
_fails_lock = threading.Lock()


# ── Projects, chats and context ─────────────────────────────────────────────

def enc(path) -> str:
    """Folder name Claude Code uses under ~/.claude/projects."""
    return re.sub(r'[^A-Za-z0-9]', '-', str(path))


def projects() -> list:
    base = CFG['base']
    out = [{'name': 'general', 'general': True, 'context': (base / 'CLAUDE.md').is_file()}]
    for d in sorted(base.iterdir(), key=lambda p: p.name.lower()):
        if d.is_dir() and not d.name.startswith('.'):
            out.append({'name': d.name, 'general': False, 'context': (d / 'CLAUDE.md').is_file()})
    return out


def project_path(name: str):
    if name == 'general':
        return CFG['base']
    if not NAME_RE.match(name or ''):
        return None
    p = CFG['base'] / name
    return p if p.is_dir() and p.resolve().parent == CFG['base'] else None


def project_of(cwd: str) -> str:
    try:
        rel = Path(cwd).resolve().relative_to(CFG['base'])
    except (ValueError, OSError):
        return ''
    return rel.parts[0] if rel.parts else 'general'


def live_sessions() -> list:
    """Running Claude sessions from ~/.claude/sessions/<pid>.json (only those under the base folder)."""
    out = []
    for f in (CLAUDE_DIR / 'sessions').glob('*.json'):
        try:
            d = json.loads(f.read_text())
            pid = int(d['pid'])
            cmd = Path(f'/proc/{pid}/cmdline').read_bytes()
        except (OSError, ValueError, KeyError, TypeError):
            continue
        if b'claude' not in cmd:
            continue
        cwd = d.get('cwd') or ''
        proj = project_of(cwd)
        if not proj:
            continue
        bridge = d.get('bridgeSessionId') or ''
        sid = d.get('sessionId') or ''
        info = {}
        if UUID_RE.match(sid):
            f2 = CLAUDE_DIR / 'projects' / enc(cwd) / f'{sid}.jsonl'
            try:
                info = chat_info(f2) if f2.is_file() else {}
            except OSError:
                info = {}
        out.append({
            'pid': pid, 'id': sid, 'project': proj,
            'title': info.get('title') or info.get('prompt') or '',
            'status': d.get('status') or '',
            'url': f'https://claude.ai/code/{bridge}' if re.match(r'^session_[A-Za-z0-9]+$', bridge) else '',
            'updated': (d.get('updatedAt') or 0) / 1000,
        })
    return out


_info_cache = {}


def chat_info(f: Path) -> dict:
    """Title, last prompt and start folder of a chat (.jsonl). Tolerant: if a Claude Code
    release changes the format, some data goes missing but nothing breaks."""
    st = f.stat()
    key = (str(f), st.st_mtime)
    if key in _info_cache:
        return _info_cache[key]
    title = prompt = cwd = ''
    with f.open('rb') as fh:
        for _ in range(60):
            line = fh.readline()
            if not line:
                break
            m = re.search(rb'"cwd":"((?:[^"\\]|\\.)*)"', line)
            if m:
                try:
                    cwd = json.loads(b'"' + m.group(1) + b'"')
                except ValueError:
                    pass
                break
        fh.seek(max(0, st.st_size - 400_000))
        tail = fh.read().split(b'\n')
    for line in reversed(tail):
        if not title and (line.startswith(b'{"type":"custom-title"') or line.startswith(b'{"type":"ai-title"')):
            try:
                d = json.loads(line)
                title = d.get('customTitle') or d.get('aiTitle') or ''
            except ValueError:
                pass
        elif not prompt and line.startswith(b'{"type":"last-prompt"'):
            try:
                d = json.loads(line)
                prompt = d.get('lastPrompt') or d.get('prompt') or ''
            except ValueError:
                pass
        if title and prompt:
            break
    info = {'id': f.stem, 'title': str(title)[:140], 'prompt': str(prompt)[:140], 'cwd': cwd, 'mtime': st.st_mtime}
    _info_cache[key] = info
    return info


def all_chats(project: str = '', limit: int = 80) -> list:
    out = []
    pdir = CLAUDE_DIR / 'projects'
    if not pdir.is_dir():
        return out
    for d in pdir.iterdir():
        if not d.is_dir():
            continue
        for f in d.glob('*.jsonl'):
            if not UUID_RE.match(f.stem):
                continue
            try:
                info = chat_info(f)
            except OSError:
                continue
            proj = project_of(info['cwd']) if info['cwd'] else ''
            if not proj or (project and proj != project) or not (info['title'] or info['prompt']):
                continue
            rel = os.path.relpath(info['cwd'], CFG['base'])
            out.append({'id': info['id'], 'title': info['title'], 'prompt': info['prompt'], 'mtime': info['mtime'],
                        'project': proj, 'dir': '' if rel == '.' else rel})
    out.sort(key=lambda i: -i['mtime'])
    return out[:limit]


def find_chat(sid: str):
    for f in (CLAUDE_DIR / 'projects').glob(f'*/{sid}.jsonl'):
        try:
            return chat_info(f)
        except OSError:
            return None
    return None


def context_of(name: str) -> list:
    """What Claude knows about the project: its CLAUDE.md files (the folder and one level
    below) and Claude Code's auto-memory for that folder."""
    base = project_path(name)
    if base is None:
        return []
    files = []
    cands = [base / 'CLAUDE.md'] if name == 'general' else [base / 'CLAUDE.md', *sorted(base.glob('*/CLAUDE.md'))]
    for p in cands:
        if p.is_file():
            files.append((os.path.relpath(p, CFG['base']), p))
    mem = CLAUDE_DIR / 'projects' / enc(base) / 'memory'
    if mem.is_dir():
        for p in sorted(mem.glob('*.md')):
            files.append((f'Memory · {p.name}', p))
    out = []
    for label, p in files[:30]:
        try:
            text = p.read_text(errors='replace')[:60_000]
        except OSError:
            continue
        out.append({'label': label, 'text': text})
    return out


# ── tmux ────────────────────────────────────────────────────────────────────

def tmux(*args, check=True):
    return subprocess.run([CFG['tmux'], *args], capture_output=True, text=True, check=check)


def spawn(name: str, path: Path, resume: str = '') -> dict:
    sid = resume or str(uuid.uuid4())
    # claude by absolute path and without a shell: a non-interactive shell doesn't load the user's PATH
    cmd = [CFG['claude'], '--remote-control', name, *(['--resume', sid] if resume else ['--session-id', sid])]
    if CFG['permission_mode']:
        cmd += ['--permission-mode', CFG['permission_mode']]
    s = CFG['tmux_session']
    win = name[:20]
    if tmux('has-session', '-t', f'={s}', check=False).returncode != 0:
        r = tmux('new-session', '-d', '-s', s, '-n', win, '-c', str(path), '-P', '-F', '#{pane_id}', *cmd)
    else:
        r = tmux('new-window', '-d', '-t', f'={s}:', '-n', win, '-c', str(path), '-P', '-F', '#{pane_id}', *cmd)
    pane = r.stdout.strip()
    for _ in range(40):
        time.sleep(0.5)
        for x in live_sessions():
            if x['id'] == sid and x['url']:
                return {'ok': True, 'id': sid, 'url': x['url']}
    # No link showed up: return what the terminal says (e.g. a folder-trust or login prompt)
    screen = tmux('capture-pane', '-p', '-t', pane, check=False).stdout if pane else ''
    lines = [l for l in screen.splitlines() if l.strip()][-14:]
    return {'ok': False, 'id': sid, 'error': 'Claude did not start Remote Control', 'screen': '\n'.join(lines)}


def stop(pid: int) -> bool:
    if not any(x['pid'] == pid for x in live_sessions()):
        return False
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return True
    for _ in range(20):
        time.sleep(0.25)
        if not Path(f'/proc/{pid}').exists():
            return True
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    return True


# ── HTTP ────────────────────────────────────────────────────────────────────

MIME = {'.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css',
        '.json': 'application/manifest+json', '.png': 'image/png', '.svg': 'image/svg+xml'}
CSP = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"


class Handler(BaseHTTPRequestHandler):
    server_version = 'tapcode'
    sys_version = ''
    my_ip = ''
    hosts = set()

    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype='application/json', extra=None):
        if not isinstance(body, bytes):
            body = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('Content-Security-Policy', CSP)
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def _allowed(self) -> bool:
        """Tailnet devices only, never this same machine (so a local proxy or tunnel — nginx,
        cloudflared, Funnel… — doesn't work), no proxy headers and a known Host."""
        try:
            peer = ipaddress.ip_address(self.client_address[0])
        except ValueError:
            return False
        if peer not in TAILNET_V4 or str(peer) == self.my_ip:
            return False
        if any(h in self.headers for h in PROXY_HEADERS):
            return False
        return (self.headers.get('Host') or '').lower() in self.hosts

    def _authed(self) -> bool:
        for part in (self.headers.get('Cookie') or '').split(';'):
            k, _, v = part.strip().partition('=')
            if k == COOKIE and valid_cookie(v):
                return True
        return False

    def _body(self):
        if (self.headers.get('Content-Type') or '').split(';')[0].strip() != 'application/json':
            return None
        n = min(int(self.headers.get('Content-Length') or 0), 10_000)
        try:
            return json.loads(self.rfile.read(n) or b'{}')
        except ValueError:
            return None

    def handle_one_request(self):
        try:
            super().handle_one_request()
        except (ConnectionError, TimeoutError):
            pass

    def do_GET(self):
        if not self._allowed():
            return self._send(403, {'error': 'forbidden'})
        u = urlparse(self.path)
        if not u.path.startswith('/api/'):
            name = 'index.html' if u.path == '/' else u.path.lstrip('/')
            f = (STATIC / name).resolve()
            if f.parent != STATIC.resolve() or not f.is_file():
                return self._send(404, {'error': 'no'})
            return self._send(200, f.read_bytes(), MIME.get(f.suffix, 'application/octet-stream'))
        if u.path == '/api/me':
            return self._send(200, {'auth': self._authed()})
        if not self._authed():
            return self._send(401, {'error': 'pin'})
        q = parse_qs(u.query)
        if u.path == '/api/state':
            return self._send(200, {'projects': projects(), 'live': live_sessions(), 'base': str(CFG['base']), 'version': VERSION})
        if u.path == '/api/chats':
            p = (q.get('p') or [''])[0]
            if p and project_path(p) is None:
                return self._send(400, {'error': 'Unknown project'})
            return self._send(200, {'chats': all_chats(p, 30 if p else 80)})
        if u.path == '/api/context':
            return self._send(200, {'files': context_of((q.get('p') or [''])[0])})
        return self._send(404, {'error': 'no'})

    def do_POST(self):
        if not self._allowed():
            return self._send(403, {'error': 'forbidden'})
        # CSRF: same-origin requests only, JSON only
        origin = self.headers.get('Origin')
        if origin and urlparse(origin).netloc.lower() != (self.headers.get('Host') or '').lower():
            return self._send(403, {'error': 'origen'})
        b = self._body()
        if b is None:
            return self._send(415, {'error': 'json'})
        u = urlparse(self.path)
        if u.path == '/api/login':
            with _fails_lock:
                if time.time() < _fails['until']:
                    return self._send(429, {'error': 'Too many attempts: wait 5 minutes'})
                if check_pin(str(b.get('pin', ''))):
                    _fails['n'] = 0
                    ck = f'{COOKIE}={make_cookie()}; Path=/; Max-Age={COOKIE_DAYS * 86400}; HttpOnly; SameSite=Strict'
                    return self._send(200, {'ok': True}, extra={'Set-Cookie': ck})
                _fails['n'] += 1
                if _fails['n'] >= 5:
                    _fails['n'] = 0
                    _fails['until'] = time.time() + 300
            time.sleep(1)
            return self._send(403, {'error': 'Wrong PIN'})
        if not self._authed():
            return self._send(401, {'error': 'pin'})
        if u.path == '/api/start':
            name = str(b.get('project', ''))
            path = project_path(name)
            if path is None:
                return self._send(400, {'error': 'Unknown project'})
            resume = str(b.get('resume', ''))
            if resume:
                if not UUID_RE.match(resume):
                    return self._send(400, {'error': 'Invalid chat'})
                for x in live_sessions():
                    if x['id'] == resume:  # already running: don't duplicate
                        return self._send(200, {'ok': True, 'id': resume, 'url': x['url'], 'already': True})
                # Resume from the folder it started in: Claude looks the session up by that folder
                info = find_chat(resume)
                cwd = Path(info['cwd']) if info and info['cwd'] else None
                if not cwd or not cwd.is_dir() or not project_of(str(cwd)):
                    return self._send(400, {'error': "Can't find that chat's folder"})
                path = cwd
            return self._send(200, spawn(name, path, resume))
        if u.path == '/api/new-project':
            name = str(b.get('name', '')).strip().lower()
            if not NAME_RE.match(name) or name == 'general':
                return self._send(400, {'error': 'Use lowercase letters, numbers and dashes'})
            path = CFG['base'] / name
            if path.exists():
                return self._send(400, {'error': 'Already exists'})
            path.mkdir()
            return self._send(200, spawn(name, path))
        if u.path == '/api/stop':
            try:
                pid = int(b.get('pid'))
            except (TypeError, ValueError):
                return self._send(400, {'error': 'pid'})
            return self._send(200, {'ok': stop(pid)})
        return self._send(404, {'error': 'no'})


def main():
    CFG.update(load_config())
    # No Tailscale, no start: there is no other interface to listen on
    ip = None
    for i in range(120):
        ip = tailscale_ip()
        if ip:
            break
        if i == 0:
            print('Waiting for Tailscale (tapcode only listens on the Tailscale IP)…', flush=True)
        time.sleep(5)
    if not ip:
        sys.exit('Tailscale is not connected: tapcode listens on no other interface.')
    Handler.my_ip = ip
    port = CFG['port']
    hosts = {ip, f'{ip}:{port}'}
    try:
        st = json.loads(subprocess.run(['tailscale', 'status', '--json', '--self=true', '--peers=false'],
                                       capture_output=True, text=True, timeout=10).stdout)
        dns = (st.get('Self', {}).get('DNSName') or '').rstrip('.').lower()
        if dns:
            short = dns.split('.')[0]
            hosts |= {dns, f'{dns}:{port}', short, f'{short}:{port}'}
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass
    Handler.hosts = hosts
    while True:
        try:
            srv = ThreadingHTTPServer((ip, port), Handler)
            break
        except OSError as e:
            print(f'Cannot listen on {ip}:{port} ({e}); retrying…', flush=True)
            time.sleep(5)
    srv.daemon_threads = True
    print(f'tapcode {VERSION} on http://{ip}:{port}  (base folder: {CFG["base"]})', flush=True)
    srv.serve_forever()


if __name__ == '__main__':
    main()
