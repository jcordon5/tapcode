# rcpanel

Web app (PWA) to start, resume and stop Claude Code Remote Control chats from a phone. See `README.md`.

- `rcpanel.py`: the server, Python standard library only. `static/index.html`: the whole UI, no build step. `install.sh` / `uninstall.sh`.
  `tools/make_icons.py` regenerates the PNG icons. `docs/`: README screenshots, made with fake demo data (never real chats or projects).
- User config lives outside the repo: `~/.config/rcpanel/` (`config.json`, `pin.hash`, `secret`). systemd user service `rcpanel`.
- English is the base language: code, comments, docs and installer. The UI has English and Spanish (`STR` in `index.html`,
  picked from the browser language); server error messages are English and the UI translates them.

## Rules
- **Network security is not configurable:** Tailscale IP only; connections from the machine itself are refused (that blocks local
  proxies and tunnels), and so are proxy headers and unknown `Host` values. Never add an option to listen elsewhere or skip these
  checks, not even for testing. To test from the server, use a separate script that imports the module and changes `Handler.my_ip`.
- Read `~/.claude` tolerantly: those are Claude Code internals. A missing field means showing less, never breaking.
- `claude` runs by absolute path and without a shell (`zsh -lc` doesn't load the PATH from `.zshrc`).
- A chat is resumed from the folder it started in (the `cwd` in its `.jsonl`).
- No dependencies, SVG icons and never emojis, short texts.
