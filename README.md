<div align="center">
  <img src="icons/app.png" alt="" width="90">
  <h1>iNexoTools</h1>
  <p>Captura, anota y mantén una ventana a la vista sin subir nada.</p>
</div>

App personal de escritorio. El backend está escrito en Rust con Tauri; la interfaz usa el WebView incluido en el sistema, sin servir páginas remotas ni cargar recursos externos. No es un fork de Flameshot.

### Menú rápido

En macOS, pulsa el icono de esquinas punteadas en la barra superior derecha. No aparece en el Dock. **Capturar área** y **Extraer texto de un área** están en el primer nivel. **Capturas** agrupa ventana, pantalla principal y temporizador de 5 s; **Grabación** inicia vídeo. **Abrir editor** queda como opción secundaria.

El editor permite importar o pegar una imagen, recortar, poner flechas, marcos, lápiz, texto o un recuadro opaco, deshacer, copiar al portapapeles y exportar PNG. El área tapada se aplana en la imagen exportada; la imagen original sigue disponible en la sesión hasta cerrar la app.

### Ventana encima (macOS)

Abre **Ventana encima → Fijar ventana encima…** desde el icono y elige una ventana visible. iNexoTools muestra una copia flotante en directo y movible, no cambia el nivel de la ventana original. Para cerrarla usa **Quitar ventana fijada**. Necesita el permiso de Grabación de pantalla de macOS; no usa Accesibilidad, no graba audio y no guarda el contenido. Esta opción no está disponible en Windows ni Linux.

### Qué ofrece cada sistema

| Sistema | Captura | OCR local | Vídeo |
| --- | --- | --- | --- |
| macOS | Área, ventana, pantalla principal, temporizador, barra nativa con opciones adicionales | Apple Vision, español e inglés | Área o pantalla principal mediante el capturador de macOS. El control de parada es el del sistema. |
| Windows 11 | Pantalla principal y temporizador integrados. Área, ventana y mano alzada mediante Recortes; vuelve al editor y usa **Pegar** o **Importar**. | Motor OCR de Windows con los idiomas instalados | Grabación de un área en Recortes; guarda allí el resultado. |
| Linux | Hyprland/Sway: área y pantalla con `grim` y `slurp`. KDE: `spectacle`. También admite `gnome-screenshot`/ `xfce4-screenshooter` donde estén disponibles. La captura de ventana depende del escritorio. | Tesseract con paquetes de idioma opcionales `spa` y `eng`. | En Hyprland/Sway, instala `wf-recorder`; inicia desde la bandeja y usa **Detener grabación** para finalizar el archivo. |

No hay captura automática con desplazamiento. Si el escritorio Linux no muestra iconos de bandeja, inicia con `--editor`; los permisos y las funciones de grabación dependen del compositor. En macOS, la captura puede exigir autorización de **Grabación de pantalla y del audio del sistema**. La app no modifica ese permiso y no solicita acceso al micrófono para su grabación local.

### Privacidad

Sin cuenta, telemetría ni subida de imágenes. No abre un puerto de red, no sincroniza capturas y no se inicia al encender el equipo. La captura, vídeo u OCR intermedios se guardan en una carpeta temporal privada dentro de `Downloads/IA-Temporal` y se eliminan al terminar normalmente. Si el proceso se interrumpe a la fuerza mientras captura, puede quedar esa carpeta temporal. Guardar no sobrescribe un archivo existente.

### Compilar y probar

Usa Rust estable y los [requisitos de Tauri 2](https://v2.tauri.app/start/prerequisites/) del sistema. La primera compilación descarga dependencias; la app compilada no las descarga ni necesita conexión.

```sh
cargo test --locked
node --test tests/*.test.mjs
cargo run --locked -- --editor
```

En macOS, usa el paquete generado por `scripts/bundle-macos.sh /ruta/nueva/iNexoTools.app` para probar también Vision. Este script empaqueta una compilación local para uso personal. Esa compilación no es un instalador notarizado para redistribución. No se recomienda desactivar Gatekeeper. El resto de sistemas puede ejecutar su compilación local; las comprobaciones automatizadas no sustituyen una prueba de captura con una sesión gráfica real.

Los atajos globales de macOS quedan intactos; el editor admite deshacer con ⌘/Ctrl+Z. La captura se inicia desde el menú o el botón **Capturar área**.
