#!/usr/bin/env bash
# tapcode uninstaller. Your chats and projects are not touched.
#   bash uninstall.sh          (removes the service, keeps the config and PIN)
#   bash uninstall.sh --purge  (also deletes ~/.config/tapcode)
set -euo pipefail
systemctl --user disable --now tapcode.service 2>/dev/null || true
rm -f "$HOME/.config/systemd/user/tapcode.service"
systemctl --user daemon-reload
echo "tapcode service removed."
if [[ "${1:-}" == --purge ]]; then rm -rf "$HOME/.config/tapcode"; echo "Config deleted."; fi
