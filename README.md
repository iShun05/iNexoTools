<div align="center">
  <img src="icons/app.png" alt="" width="90">
  <h1>iNexoTools</h1>
  <p>Captura, anota y mantén una ventana a la vista sin subir nada.</p>
</div>

App personal de escritorio. El backend está escrito en Rust con Tauri; la interfaz usa el WebView incluido en el sistema, sin servir páginas remotas ni cargar recursos externos. No es un fork de Flameshot.

### Menú rápido en macOS

Pulsa la **icono de iNexoTools** de la barra superior derecha. iNexoTools no abre una ventana principal ni aparece en el Dock. Guarda un área, una ventana o la pantalla directamente como PNG en Descargas, sin sobrescribir otras capturas. También puedes copiar texto mediante OCR o grabar vídeo desde el menú. **Preferencias → Permiso de captura…** abre el control de privacidad de macOS. El permiso permite capturar contenido de la pantalla; la app solo lo usa al pedir una captura, una grabación o una vista en directo.

**Ventanas flotantes → Nota flotante** abre una nota real y editable, guardada solo en este Mac. Puedes moverla, redimensionarla y escribir con ella por encima de otras ventanas; macOS decide la superposición en algunos modos de pantalla completa. No requiere permisos de captura.

**Ventanas flotantes → Vista en directo de ventana…** sirve para ver otra ventana, no para escribir en ella. iNexoTools no cambia el nivel ni redirige el teclado a otra app en un Space de pantalla completa. Si necesitas interactuar con dos apps originales, usa Split View o coloca ambas en el mismo escritorio.

En Windows y Linux, el editor opcional permite importar y pegar imágenes, recortar, dibujar, censurar, copiar y exportar PNG; la captura disponible depende del escritorio.

### Qué ofrece cada sistema

| Sistema | Captura | OCR local | Vídeo |
| --- | --- | --- | --- |
| macOS | Área, ventana, pantalla principal y temporizador; PNG a Descargas | Apple Vision, español e inglés | Área o pantalla principal mediante el capturador de macOS. El control de parada es el del sistema. |
| Windows 11 | Pantalla principal y temporizador integrados. Área, ventana y mano alzada mediante Recortes; vuelve al editor y usa **Pegar** o **Importar**. | Motor OCR de Windows con los idiomas instalados | Grabación de un área en Recortes; guarda allí el resultado. |
| Linux | Hyprland/Sway: área y pantalla con `grim` y `slurp`. KDE: `spectacle`. También admite `gnome-screenshot`/ `xfce4-screenshooter` donde estén disponibles. Si hace falta, usa el portal XDG interactivo: las opciones dependen del compositor. | Tesseract con paquetes de idioma opcionales `spa` y `eng`. | En Hyprland/Sway, instala `wf-recorder`; inicia desde la bandeja y usa **Detener grabación** para finalizar el archivo. |

No hay captura automática con desplazamiento. Si el escritorio Linux no muestra iconos de bandeja, inicia con `--editor`; los permisos y las funciones de grabación dependen del compositor. En macOS, la captura puede exigir autorización de **Grabación de pantalla y del audio del sistema**. La app no modifica ese permiso y no solicita acceso al micrófono para su grabación local.

### Privacidad

Sin cuenta, telemetría ni subida de imágenes. No abre un puerto de red, no sincroniza capturas y no se abre al iniciar sesión a menos que marques la opción en macOS. La captura, vídeo u OCR intermedios se guardan en una carpeta temporal privada dentro de `Downloads/IA-Temporal` y se eliminan al terminar normalmente. Si el proceso se interrumpe a la fuerza mientras captura, puede quedar esa carpeta temporal. Guardar no sobrescribe un archivo existente.

### Compilar y probar

Usa Rust estable y los [requisitos de Tauri 2](https://v2.tauri.app/start/prerequisites/) del sistema. La primera compilación descarga dependencias; la app compilada no las descarga ni necesita conexión.

```sh
cargo test --locked
node --test tests/*.test.mjs
cargo run --locked -- --editor  # abre el editor solo en Windows y Linux
```

En macOS, usa el paquete generado por `scripts/bundle-macos.sh /ruta/nueva/iNexoTools.app` para probar también Vision. Este script empaqueta una compilación local para uso personal. Esa compilación no es un instalador notarizado para redistribución. No se recomienda desactivar Gatekeeper. El resto de sistemas puede ejecutar su compilación local; las comprobaciones automatizadas no sustituyen una prueba de captura con una sesión gráfica real.

Los atajos del sistema quedan intactos. **Preferencias → Atajo para capturar un área** permite elegir un atajo global de la app (macOS, Windows y Linux/X11); en Wayland se respeta el compositor. **Abrir al iniciar sesión** usa los Ítems de inicio de macOS. **Diagnóstico** distingue la autorización de captura del acceso a Descargas.

**Más capturas → Repetir último modo** vuelve a abrir el tipo de captura anterior en macOS; en el modo área vuelves a seleccionar el rectángulo. **Abrir última captura** abre el último PNG de esa sesión. **Capturar y censurar…** abre el editor solo para esa acción. Censurar sustituye los píxeles por un bloque opaco y descarta el historial de edición del documento; no modifica un original que ya exista.
