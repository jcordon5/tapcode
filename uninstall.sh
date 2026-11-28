#!/usr/bin/env bash
# rcpanel uninstaller. Your chats and projects are not touched.
#   bash uninstall.sh          (removes the service, keeps the config and PIN)
#   bash uninstall.sh --purge  (also deletes ~/.config/rcpanel)
set -euo pipefail
systemctl --user disable --now rcpanel.service 2>/dev/null || true
rm -f "$HOME/.config/systemd/user/rcpanel.service"
systemctl --user daemon-reload
echo "rcpanel service removed."
if [[ "${1:-}" == --purge ]]; then rm -rf "$HOME/.config/rcpanel"; echo "Config deleted."; fi
