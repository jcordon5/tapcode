# rcpanel

**Your Claude Code chats on your phone, no terminal needed.**

You run Claude Code on a server or VPS. From your phone you want to start a chat that works on your projects, or pick up yesterday's. Without rcpanel that means SSH, `cd` into the folder, run `claude`, turn on `/remote-control` and keep that terminal alive. With rcpanel it's one tap.

<p align="center">
  <img src="docs/home.png" width="200" alt="Running chats and projects">
  <img src="docs/project.png" width="200" alt="A project: new chat, context and previous chats">
  <img src="docs/all.png" width="200" alt="All chats, newest first">
  <img src="docs/context.png" width="200" alt="Project context: CLAUDE.md and memory">
</p>

- **Projects:** every folder in your base folder is a tile. *New chat* starts Claude there with Remote Control on and gives you a button to continue in the Claude app.
- **Resume:** each project's previous chats, by title. Tap one to reopen it with `--resume`, in the folder it started in.
- **Running:** which chats are alive and whether they are working or waiting. *Open* or *Stop*; the conversation is kept.
- **All chats:** every chat, newest first, tagged with its folder.
- **Context:** the project's `CLAUDE.md` and the memory Claude keeps about it.
- **New project:** creates the folder and opens the first chat in it.

Under the hood each chat is a tmux window running `claude --remote-control`. It keeps running when you close your phone, and you can look at it from a terminal with `tmux attach`.

The interface is in English, or in Spanish if your phone is set to Spanish. Light and dark mode follow the system.

## Install

Requirements: Linux with systemd, Claude Code logged in, Python 3.8+, tmux and [Tailscale](https://tailscale.com). The installer offers to install tmux and Tailscale if they are missing.

```bash
git clone <this repo> ~/rcpanel
bash ~/rcpanel/install.sh
```

It asks for your base folder, the tmux session, the permission mode and a PIN. At the end it prints the address, something like `http://100.x.y.z:8790`. Open it on your phone with Tailscale connected and add it to your home screen.

- Update: `git pull`, then `systemctl --user restart rcpanel`.
- Change settings or the PIN: run `install.sh` again.
- Uninstall: `bash uninstall.sh`, or `bash uninstall.sh --purge` to also delete the config. Your chats and projects are never touched.

## Security

rcpanel starts Claude Code with access to your server, so **it must not be reachable from the internet, and by design it can't be**:

- **It only listens on the Tailscale IP.** There is no setting to listen anywhere else. Without Tailscale connected, it doesn't start.
- **It only answers other devices on your tailnet.** Connections from the server itself are refused, so a proxy or tunnel on the server (nginx, Caddy, cloudflared, ngrok, Tailscale Funnel…) gets a 403. Requests with proxy headers or an unknown `Host` are refused too.
- **6-digit PIN.** Only its hash is stored (PBKDF2), in `~/.config/rcpanel/`, mode 600. After 5 wrong attempts it locks for 5 minutes. The session is a signed cookie, `HttpOnly` and `SameSite=Strict`, valid for 90 days.
- **CSRF protection, a strict CSP, no dependencies** (Python standard library only) and validated project names: nothing can escape the base folder.

What it doesn't cover: someone with access to your server deliberately forwarding it from another machine on your tailnet, or someone on your tailnet who knows your PIN. Only share your tailnet with your own devices.

## How it works

- Running chats: `~/.claude/sessions/<pid>.json`, with the tmux window, the status and the remote link.
- Previous chats: `~/.claude/projects/<folder>/*.jsonl`.
- Start: `tmux new-window … claude --remote-control <project> --session-id <uuid>` (or `--resume <id>`).
- Stop: SIGTERM to the Claude process.

The files under `~/.claude` are Claude Code internals. If a release changes them, the panel shows less (titles or status), but starting and resuming chats keeps working.
