#!/usr/bin/env bash
# rcpanel: desinstalar. No toca tus chats ni tus proyectos.
#   bash uninstall.sh          (quita el servicio, conserva la configuración y el PIN)
#   bash uninstall.sh --purge  (borra también ~/.config/rcpanel)
set -euo pipefail
systemctl --user disable --now rcpanel.service 2>/dev/null || true
rm -f "$HOME/.config/systemd/user/rcpanel.service"
systemctl --user daemon-reload
echo "Servicio rcpanel quitado."
if [[ "${1:-}" == --purge ]]; then rm -rf "$HOME/.config/rcpanel"; echo "Configuración borrada."; fi
