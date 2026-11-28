# rcpanel

Web app (PWA) para abrir, retomar y parar chats de Claude Code con control remoto desde el móvil. Ver `README.md`.

- `rcpanel.py`: servidor, solo biblioteca estándar. `static/index.html`: toda la interfaz, sin build. `install.sh` / `uninstall.sh`.
  `tools/make_icons.py` regenera los PNG del icono.
- Configuración del usuario fuera del repo: `~/.config/rcpanel/` (`config.json`, `pin.hash`, `secret`). Servicio de systemd de usuario `rcpanel`.

## Reglas
- **La seguridad de red no es configurable:** solo IP de Tailscale, se rechazan las conexiones desde la propia máquina (corta proxies y túneles locales),
  las cabeceras de proxy y los `Host` desconocidos. No añadir opciones para escuchar en otra interfaz ni para saltarse estas comprobaciones, tampoco para pruebas.
  Para probar desde el propio servidor, usa un script aparte que importe el módulo y cambie `Handler.my_ip`.
- Leer `~/.claude` de forma tolerante: son ficheros internos de Claude Code. Si falta un campo, se muestra menos, pero nunca debe romperse.
- `claude` se lanza por su ruta absoluta y sin shell (`zsh -lc` no carga el PATH de `.zshrc`).
- Un chat se retoma desde la carpeta donde empezó (la `cwd` del `.jsonl`).
- Sin dependencias, iconos SVG y nunca emojis, textos cortos.
