#!/usr/bin/env bash
# rcpanel installer. Run it as the user you use Claude Code with (not as root).
#   bash install.sh
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF="$HOME/.config/rcpanel"
UNIT_DIR="$HOME/.config/systemd/user"
B=$'\e[1m'; D=$'\e[2m'; R=$'\e[0m'; G=$'\e[32m'; Y=$'\e[33m'; E=$'\e[31m'

say()  { printf '%s\n' "$*"; }
ok()   { printf '%s✓%s %s\n' "$G" "$R" "$*"; }
warn() { printf '%s!%s %s\n' "$Y" "$R" "$*"; }
die()  { printf '%s✗ %s%s\n' "$E" "$*" "$R" >&2; exit 1; }
ask()  { local p="$1" def="${2:-}" a; read -r -p "$p${def:+ [$def]}: " a </dev/tty; printf '%s' "${a:-$def}"; }
confirm() { local a; read -r -p "$1 [Y/n]: " a </dev/tty; [[ -z "$a" || "$a" =~ ^[yYsS] ]]; }

say "${B}rcpanel${R}: your Claude Code chats on your phone, no terminal needed."
say ""

[[ $EUID -eq 0 ]] && die "Don't run this as root: use the user you work with Claude Code as."
[[ "$(uname -s)" == Linux ]] || die "Linux with systemd only, for now."
command -v systemctl >/dev/null || die "systemd is required."

# ── Requirements ──
command -v python3 >/dev/null || die "python3 is missing."
python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' || die "Python 3.8 or newer is required."
ok "Python $(python3 -V | cut -d' ' -f2)"

if ! command -v tmux >/dev/null; then
  warn "tmux is missing."
  if command -v apt-get >/dev/null && confirm "Install it with apt?"; then sudo apt-get install -y tmux; else die "Install tmux and run this again."; fi
fi
ok "tmux $(tmux -V | cut -d' ' -f2)"

CLAUDE="$(command -v claude || true)"
[[ -z "$CLAUDE" && -x "$HOME/.local/bin/claude" ]] && CLAUDE="$HOME/.local/bin/claude"
[[ -n "$CLAUDE" ]] || die "Claude Code (claude) not found. Install it: https://docs.claude.com/en/docs/claude-code"
"$CLAUDE" auth status 2>/dev/null | grep -q '"loggedIn": *true' || die "Claude Code is not logged in: run 'claude' and sign in."
ok "Claude Code $("$CLAUDE" --version 2>/dev/null | cut -d' ' -f1) ($CLAUDE)"

# Tailscale: rcpanel only listens there (that is what keeps it off the internet)
if ! command -v tailscale >/dev/null; then
  warn "rcpanel only works over Tailscale (a private network between your devices), and it isn't installed."
  if confirm "Install it with the official script (https://tailscale.com/install.sh)?"; then
    curl -fsSL https://tailscale.com/install.sh | sh
  else
    die "Install Tailscale and run this again."
  fi
fi
if ! tailscale ip -4 >/dev/null 2>&1; then
  warn "Tailscale is not connected. A link will show up to add this server to your account."
  sudo tailscale up
fi
TSIP="$(tailscale ip -4 | head -1)"
[[ "$TSIP" =~ ^100\. ]] || die "Couldn't get the Tailscale IP."
ok "Tailscale $TSIP"
say ""

# ── Questions ──
mkdir -p "$CONF"; chmod 700 "$CONF"
OLD_BASE="" OLD_TMUX="" OLD_PORT="" OLD_MODE=""
if [[ -f "$CONF/config.json" ]]; then
  eval "$(python3 - "$CONF/config.json" <<'EOF'
import json, shlex, sys
c = json.load(open(sys.argv[1]))
for k, v in (('OLD_BASE', 'base_dir'), ('OLD_TMUX', 'tmux_session'), ('OLD_PORT', 'port'), ('OLD_MODE', 'permission_mode')):
    print(f'{k}={shlex.quote(str(c.get(v, "")))}')
EOF
)"
  say "${D}Existing config found: press Enter to keep each value.${R}"
fi

say "${B}1. Base folder${R}: each subfolder becomes a project in the panel."
BASE="$(ask "   Folder" "${OLD_BASE:-$HOME/projects}")"
BASE="${BASE/#\~/$HOME}"
mkdir -p "$BASE"; BASE="$(cd "$BASE" && pwd)"
case "$BASE" in "$HOME"|/|/root|/etc*|/usr*|/var*|/bin*|/sbin*|/boot*) die "Pick a projects folder, not $BASE.";; esac

say "${B}2. tmux session${R} where chats open (one window per chat; from a terminal: tmux attach -t <name>)."
EXIST="$(tmux ls -F '#{session_name}' 2>/dev/null | paste -sd, - || true)"
[[ -n "$EXIST" ]] && say "   ${D}Sessions you already have: $EXIST${R}"
TMUXS="$(ask "   Name" "${OLD_TMUX:-claude}")"
[[ "$TMUXS" =~ ^[A-Za-z0-9_-]+$ ]] || die "Use letters, numbers, - or _."

say "${B}3. Permissions${R} for chats you start from your phone."
say "   ${D}Enter = your Claude Code settings. Others: default, acceptEdits, auto, plan.${R}"
MODE="$(ask "   Mode" "${OLD_MODE:-}")"
[[ "$MODE" =~ ^(|default|acceptEdits|auto|plan|dontAsk|bypassPermissions)$ ]] || die "Invalid mode."
[[ "$MODE" == bypassPermissions ]] && warn "bypassPermissions lets Claude do anything without asking."

PORT="${OLD_PORT:-8790}"

say "${B}4. PIN${R}: 6 digits to sign in from your phone."
if [[ -f "$CONF/pin.hash" ]] && confirm "   There is a PIN already. Keep it?"; then
  :
else
  while true; do
    read -r -s -p "   PIN: " P1 </dev/tty; echo
    read -r -s -p "   Again: " P2 </dev/tty; echo
    [[ "$P1" =~ ^[0-9]{6}$ ]] || { warn "It must be 6 digits."; continue; }
    [[ "$P1" == "$P2" ]] || { warn "They don't match."; continue; }
    [[ "$P1" =~ ^(0{6}|1{6}|123456|654321)$ ]] && { warn "Too easy."; continue; }
    break
  done
  PIN="$P1" python3 - "$CONF/pin.hash" <<'EOF'
import hashlib, os, secrets, sys
salt = secrets.token_bytes(16)
h = hashlib.pbkdf2_hmac('sha256', os.environ['PIN'].encode(), salt, 200_000).hex()
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.write(fd, f'{salt.hex()}:{h}\n'.encode()); os.close(fd)
EOF
  unset P1 P2
  rm -f "$CONF/secret"   # new PIN: signs out every phone
fi

python3 - "$CONF/config.json" "$BASE" "$TMUXS" "$PORT" "$MODE" "$CLAUDE" <<'EOF'
import json, os, sys
f, base, tm, port, mode, claude = sys.argv[1:]
json.dump({'base_dir': base, 'tmux_session': tm, 'port': int(port), 'permission_mode': mode, 'claude': claude},
          open(f, 'w'), indent=2)
os.chmod(f, 0o600)
EOF
ok "Config saved in $CONF"

# ── Trust the base folder (otherwise Claude would ask and the chat would never start) ──
TRUSTED="$(python3 - "$BASE" <<'EOF'
import json, os, sys
try:
    d = json.load(open(os.path.expanduser('~/.claude.json')))
    print('1' if d.get('projects', {}).get(sys.argv[1], {}).get('hasTrustDialogAccepted') else '0')
except Exception:
    print('?')
EOF
)"
if [[ "$TRUSTED" != 1 ]]; then
  say ""
  warn "Claude Code doesn't trust $BASE yet."
  say "   Claude will open there now: accept trusting the folder, then quit with ${B}/exit${R}."
  read -r -p "   Press Enter to continue…" _ </dev/tty
  (cd "$BASE" && "$CLAUDE" </dev/tty >/dev/tty) || true
fi

# ── Service ──
mkdir -p "$UNIT_DIR"
cat > "$UNIT_DIR/rcpanel.service" <<EOF
[Unit]
Description=rcpanel: Claude Code Remote Control chats from your phone
After=network-online.target tailscaled.service

[Service]
ExecStart=$(command -v python3) $DIR/rcpanel.py
Environment=PATH=$(dirname "$CLAUDE"):/usr/local/bin:/usr/bin:/bin
Restart=always
RestartSec=5
# If this service started tmux, restarting the panel must not close the chats
KillMode=process

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable rcpanel.service >/dev/null 2>&1
systemctl --user restart rcpanel.service
ok "rcpanel service running"

if [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]]; then
  say "   To start on boot without anyone logging in, systemd needs 'linger' for your user."
  if confirm "   Enable it? (needs sudo)"; then sudo loginctl enable-linger "$USER" && ok "Linger enabled"; fi
fi

sleep 2
systemctl --user is-active --quiet rcpanel.service || die "The service doesn't start: journalctl --user -u rcpanel -n 30"

say ""
say "${B}Done.${R} With Tailscale on your phone, open:"
say ""
say "   ${B}http://$TSIP:$PORT${R}"
say ""
say "On iPhone: Safari → Share → “Add to Home Screen”. On Android: Chrome → menu → “Add to Home screen”."
say "${D}It only answers your Tailscale devices; it can't be opened from the internet or the local network.${R}"
