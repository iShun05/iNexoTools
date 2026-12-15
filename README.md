<div align="center">
  <img src="icons/app.png" alt="" width="90">
  <h1>iNexoScreenshot</h1>
  <p>Recorta y anota capturas sin subirlas a ningún sitio.</p>
</div>

App personal de escritorio. El backend está escrito en Rust con Tauri; la interfaz usa el WebView incluido en el sistema, sin servir páginas remotas ni cargar recursos externos. No es un fork de Flameshot.

### Qué incluye

- Menú en la barra superior de macOS o en la bandeja del sistema cuando el escritorio la ofrece.
- Importación local de PNG, JPEG y WebP. Recorte, flechas, marcos, lápiz, texto, recuadro opaco y deshacer.
- Copia al portapapeles mediante el botón **Copiar** y exportación a PNG mediante un diálogo local. Guardar no sobrescribe un archivo existente.
- Sin cuenta, telemetría ni subida de imágenes. No abre un puerto de red, no sincroniza capturas y no se inicia al encender el equipo.

### Captura por sistema

| Sistema | Implementación |
| --- | --- |
| macOS | Selector de área de macOS. El primer uso puede exigir permiso de Grabación de pantalla. No altera los atajos del sistema. |
| Windows | Captura el monitor principal y abre la imagen en el editor para recortarla. Usa Windows PowerShell y las bibliotecas gráficas incluidas en Windows. |
| Linux | Hyprland/Sway: `slurp` y `grim`. KDE: `spectacle`. También admite `gnome-screenshot` y `xfce4-screenshooter` donde estén disponibles. En escritorios sin bandeja, inicia con `--editor`; si tu compositor no admite la captura integrada, toma el recorte nativo e impórtalo. |

La captura intermedia se guarda en una carpeta temporal privada dentro de `Downloads/IA-Temporal` y se elimina al terminar normalmente la operación. El editor conserva la imagen en memoria. Si el proceso se interrumpe a la fuerza mientras captura, puede quedar esa carpeta temporal.

### Compilar y probar

Usa Rust estable y los [requisitos de Tauri 2](https://v2.tauri.app/start/prerequisites/) del sistema. La primera compilación descarga dependencias; la app compilada no las descarga ni necesita conexión.

```sh
cargo test --locked
node --test tests/*.test.mjs
cargo run --locked -- --editor
```

En macOS, `scripts/bundle-macos.sh` empaqueta una compilación local para uso personal. Esa compilación no es un instalador notarizado para redistribución. No se recomienda desactivar Gatekeeper. El resto de sistemas puede ejecutar su compilación local; las comprobaciones automatizadas no sustituyen una prueba de captura con una sesión gráfica real.

Los atajos globales de macOS quedan intactos; el editor admite deshacer con ⌘/Ctrl+Z. La captura se inicia desde el menú o el botón **Nueva captura**.
