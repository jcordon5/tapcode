#!/usr/bin/env bash
# rcpanel: instalador. Ejecútalo como el usuario con el que usas Claude Code (no como root).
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
confirm() { local a; read -r -p "$1 [S/n]: " a </dev/tty; [[ -z "$a" || "$a" =~ ^[sSyY] ]]; }

say "${B}rcpanel${R}: tus chats de Claude Code en el móvil, sin abrir la terminal."
say ""

[[ $EUID -eq 0 ]] && die "No lo ejecutes como root: usa el usuario con el que trabajas con Claude."
[[ "$(uname -s)" == Linux ]] || die "Por ahora solo Linux con systemd."
command -v systemctl >/dev/null || die "Hace falta systemd."

# ── Requisitos ──
command -v python3 >/dev/null || die "Falta python3."
python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' || die "Hace falta Python 3.8 o superior."
ok "Python $(python3 -V | cut -d' ' -f2)"

if ! command -v tmux >/dev/null; then
  warn "Falta tmux."
  if command -v apt-get >/dev/null && confirm "¿Lo instalo con apt?"; then sudo apt-get install -y tmux; else die "Instala tmux y vuelve a ejecutar."; fi
fi
ok "tmux $(tmux -V | cut -d' ' -f2)"

CLAUDE="$(command -v claude || true)"
[[ -z "$CLAUDE" && -x "$HOME/.local/bin/claude" ]] && CLAUDE="$HOME/.local/bin/claude"
[[ -n "$CLAUDE" ]] || die "No encuentro Claude Code (claude). Instálalo: https://docs.claude.com/en/docs/claude-code"
"$CLAUDE" auth status 2>/dev/null | grep -q '"loggedIn": *true' || die "Claude Code no tiene la sesión iniciada: ejecuta 'claude' y entra con tu cuenta."
ok "Claude Code $("$CLAUDE" --version 2>/dev/null | cut -d' ' -f1) ($CLAUDE)"

# Tailscale: rcpanel solo escucha ahí (es lo que impide que quede expuesto a internet)
if ! command -v tailscale >/dev/null; then
  warn "rcpanel solo funciona a través de Tailscale (una red privada entre tus dispositivos), y no está instalado."
  if confirm "¿Lo instalo con el script oficial (https://tailscale.com/install.sh)?"; then
    curl -fsSL https://tailscale.com/install.sh | sh
  else
    die "Instala Tailscale y vuelve a ejecutar."
  fi
fi
if ! tailscale ip -4 >/dev/null 2>&1; then
  warn "Tailscale no está conectado. Se abrirá un enlace para conectar este servidor a tu cuenta."
  sudo tailscale up
fi
TSIP="$(tailscale ip -4 | head -1)"
[[ "$TSIP" =~ ^100\. ]] || die "No consigo la IP de Tailscale."
ok "Tailscale $TSIP"
say ""

# ── Preguntas ──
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
  say "${D}Ya había una configuración: pulsa Intro para mantener cada valor.${R}"
fi

say "${B}1. Carpeta base${R}: cada subcarpeta será un proyecto en el panel."
BASE="$(ask "   Carpeta" "${OLD_BASE:-$HOME/projects}")"
BASE="${BASE/#\~/$HOME}"
mkdir -p "$BASE"; BASE="$(cd "$BASE" && pwd)"
case "$BASE" in "$HOME"|/|/root|/etc*|/usr*|/var*|/bin*|/sbin*|/boot*) die "Elige una carpeta de proyectos, no $BASE.";; esac

say "${B}2. Sesión de tmux${R} donde se abrirán los chats (una ventana por chat; desde la terminal: tmux attach -t <nombre>)."
EXIST="$(tmux ls -F '#{session_name}' 2>/dev/null | paste -sd, - || true)"
[[ -n "$EXIST" ]] && say "   ${D}Sesiones que ya tienes: $EXIST${R}"
TMUXS="$(ask "   Nombre" "${OLD_TMUX:-claude}")"
[[ "$TMUXS" =~ ^[A-Za-z0-9_-]+$ ]] || die "Usa letras, números, - o _."

say "${B}3. Permisos${R} de los chats que abras desde el móvil."
say "   ${D}Intro = los de tu configuración de Claude Code. Otras: default, acceptEdits, auto, plan.${R}"
MODE="$(ask "   Modo" "${OLD_MODE:-}")"
[[ "$MODE" =~ ^(|default|acceptEdits|auto|plan|dontAsk|bypassPermissions)$ ]] || die "Modo no válido."
[[ "$MODE" == bypassPermissions ]] && warn "bypassPermissions deja a Claude hacer cualquier cosa sin preguntar."

PORT="${OLD_PORT:-8790}"

say "${B}4. PIN${R} de 6 cifras para entrar desde el móvil."
if [[ -f "$CONF/pin.hash" ]] && confirm "   Ya hay un PIN. ¿Lo mantienes?"; then
  :
else
  while true; do
    read -r -s -p "   PIN: " P1 </dev/tty; echo
    read -r -s -p "   Repítelo: " P2 </dev/tty; echo
    [[ "$P1" =~ ^[0-9]{6}$ ]] || { warn "Tienen que ser 6 cifras."; continue; }
    [[ "$P1" == "$P2" ]] || { warn "No coinciden."; continue; }
    [[ "$P1" =~ ^(0{6}|1{6}|123456|654321|111111|000000)$ ]] && { warn "Demasiado fácil."; continue; }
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
  rm -f "$CONF/secret"   # PIN nuevo: cierra las sesiones abiertas en los móviles
fi

python3 - "$CONF/config.json" "$BASE" "$TMUXS" "$PORT" "$MODE" "$CLAUDE" <<'EOF'
import json, os, sys
f, base, tm, port, mode, claude = sys.argv[1:]
json.dump({'base_dir': base, 'tmux_session': tm, 'port': int(port), 'permission_mode': mode, 'claude': claude},
          open(f, 'w'), indent=2)
os.chmod(f, 0o600)
EOF
ok "Configuración en $CONF"

# ── Confianza en la carpeta base (si no, Claude preguntaría y el chat no arrancaría) ──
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
  warn "Claude Code aún no confía en $BASE."
  say "   Ahora se abrirá Claude ahí: acepta confiar en la carpeta y sal con ${B}/exit${R}."
  read -r -p "   Pulsa Intro para continuar…" _ </dev/tty
  (cd "$BASE" && "$CLAUDE" </dev/tty >/dev/tty) || true
fi

# ── Servicio ──
mkdir -p "$UNIT_DIR"
cat > "$UNIT_DIR/rcpanel.service" <<EOF
[Unit]
Description=rcpanel: chats de Claude Code con control remoto
After=network-online.target tailscaled.service

[Service]
ExecStart=$(command -v python3) $DIR/rcpanel.py
Environment=PATH=$(dirname "$CLAUDE"):/usr/local/bin:/usr/bin:/bin
Restart=always
RestartSec=5
# Si el servicio arrancó tmux, reiniciar el panel no cierra los chats
KillMode=process

[Install]
WantedBy=default.target
EOF
systemctl --user daemon-reload
systemctl --user enable rcpanel.service >/dev/null 2>&1
systemctl --user restart rcpanel.service
ok "Servicio rcpanel en marcha"

if [[ "$(loginctl show-user "$USER" -p Linger --value 2>/dev/null)" != yes ]]; then
  say "   Para que arranque solo al reiniciar el servidor (sin iniciar sesión) hace falta 'linger'."
  if confirm "   ¿Lo activo? (pide sudo)"; then sudo loginctl enable-linger "$USER" && ok "Linger activado"; fi
fi

sleep 2
systemctl --user is-active --quiet rcpanel.service || die "El servicio no arranca: journalctl --user -u rcpanel -n 30"

say ""
say "${B}Listo.${R} Con Tailscale conectado en el móvil, abre:"
say ""
say "   ${B}http://$TSIP:$PORT${R}"
say ""
say "En el iPhone: Safari → Compartir → «Añadir a pantalla de inicio»."
say "${D}Solo responde a tus dispositivos de Tailscale; desde internet o desde la red local no se puede abrir.${R}"
