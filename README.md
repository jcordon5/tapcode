# rcpanel

**Tus chats de Claude Code en el móvil, sin abrir la terminal.**

Tienes Claude Code en un servidor o VPS. Desde el móvil quieres empezar un chat que trabaje en tus proyectos, o retomar uno de ayer. Sin rcpanel tienes que entrar por SSH, ir a la carpeta, lanzar `claude`, activar `/remote-control` y no cerrar esa terminal. Con rcpanel es un toque:

- **Proyectos:** cada carpeta de tu carpeta base es una baldosa. *Nuevo chat* abre Claude ahí con el control remoto activado y te da el botón para seguir en la app de Claude.
- **Retomar:** los chats anteriores de cada proyecto, con su título. Tocar uno lo reabre con `--resume` en la carpeta donde empezó.
- **Abiertos:** qué chats están vivos y si están trabajando o esperando. *Abrir* o *Parar*; la conversación queda guardada.
- **Todos:** todos los chats, del más reciente al más antiguo, con su carpeta.
- **Contexto:** el `CLAUDE.md` del proyecto y la memoria que Claude guarda de él.
- **Nuevo proyecto:** crea la carpeta y abre ahí el primer chat.

Por debajo, cada chat es una ventana de tmux con `claude --remote-control`. Sigue vivo aunque cierres el móvil, y puedes verlo desde la terminal con `tmux attach`.

## Instalar

Requisitos: Linux con systemd, Claude Code con la sesión iniciada, Python 3.8+, tmux y [Tailscale](https://tailscale.com). El instalador ofrece instalar tmux y Tailscale si faltan.

```bash
git clone <este repo> ~/rcpanel
bash ~/rcpanel/install.sh
```

Te pregunta la carpeta base, la sesión de tmux, el modo de permisos y un PIN. Al terminar te da la dirección, del tipo `http://100.x.y.z:8790`. Ábrela en el móvil con Tailscale conectado y añádela a la pantalla de inicio.

- Actualizar: `git pull` y `systemctl --user restart rcpanel`.
- Cambiar la configuración o el PIN: vuelve a ejecutar `install.sh`.
- Desinstalar: `bash uninstall.sh`, o `bash uninstall.sh --purge` para borrar también la configuración. Tus chats y proyectos no se tocan.

## Seguridad

rcpanel lanza Claude Code con acceso a tu servidor, así que **no debe poder abrirse desde internet, y por diseño no puede**:

- **Solo escucha en la IP de Tailscale.** No hay ninguna opción para escuchar en otra interfaz. Sin Tailscale conectado, no arranca.
- **Solo atiende a otros dispositivos de tu tailnet.** Rechaza las conexiones que vienen de la propia máquina, así que un proxy o túnel montado en el servidor (nginx, Caddy, cloudflared, ngrok, Tailscale Funnel…) recibe un 403. También rechaza las peticiones con cabeceras de proxy y las que traen un `Host` desconocido.
- **PIN de 6 cifras.** Se guarda solo su hash (PBKDF2), en `~/.config/rcpanel/`, con permisos 600. Tras 5 fallos se bloquea 5 minutos. La sesión es una cookie firmada, `HttpOnly` y `SameSite=Strict`, de 90 días.
- **Protección CSRF, CSP estricta, sin dependencias** (solo la biblioteca estándar de Python) y nombres de proyecto validados: no se puede salir de la carpeta base.

Lo que no cubre: alguien con acceso a tu servidor que monte a propósito un reenvío desde otro equipo de la tailnet, o alguien con tu PIN dentro de tu tailnet. Comparte la tailnet solo con dispositivos tuyos.

## Cómo funciona

- Chats vivos: `~/.claude/sessions/<pid>.json`, con su ventana de tmux, su estado y el enlace remoto.
- Chats anteriores: `~/.claude/projects/<carpeta>/*.jsonl`.
- Abrir: `tmux new-window … claude --remote-control <proyecto> --session-id <uuid>` (o `--resume <id>`).
- Parar: SIGTERM al proceso de Claude.

Los ficheros de `~/.claude` son internos de Claude Code. Si una versión los cambia, el panel muestra menos información (títulos o estado), pero abrir y retomar chats sigue funcionando.
