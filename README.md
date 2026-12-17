<div align="center">
  <img src="icons/app.png" alt="" width="90">
  <h1>iNexoTools</h1>
  <p>Captura, anota y mantén una ventana a la vista sin subir nada.</p>
</div>

App personal de escritorio. El backend está escrito en Rust con Tauri; la interfaz usa el WebView incluido en el sistema, sin servir páginas remotas ni cargar recursos externos. No es un fork de Flameshot.

### Menú rápido en macOS

Pulsa el icono de iNexoTools en la barra superior derecha. Se abre un panel nativo con **Captura**, **Reciente** y **Ajustes**, sin ventana principal ni icono en el Dock. Las capturas normales se copian al portapapeles en PNG. **Reciente → Guardar PNG en Descargas** guarda la última captura de la sesión cuando lo quieras y sin sobrescribir otras. El vídeo sigue guardándose como archivo.

**Captura** agrupa área, ventana, pantalla principal y temporizador con la extracción de texto, la censura, las grabaciones y las ventanas flotantes. La **Nota flotante** es editable y local; no necesita permiso de captura. **Vista en directo** solo permite ver otra ventana: no cambia su nivel ni redirige el teclado. macOS decide la superposición en algunos modos de pantalla completa.

En Windows y Linux, el editor opcional permite importar y pegar imágenes, recortar, dibujar, censurar, copiar y exportar PNG; la captura disponible depende del escritorio.

### Qué ofrece cada sistema

| Sistema | Captura | OCR local | Vídeo |
| --- | --- | --- | --- |
| macOS | Área, ventana, pantalla principal y temporizador; PNG al portapapeles | Apple Vision, español e inglés | Área o pantalla principal mediante el capturador de macOS. El control de parada es el del sistema. |
| Windows 11 | Pantalla principal y temporizador integrados. Área, ventana y mano alzada mediante Recortes; vuelve al editor y usa **Pegar** o **Importar**. | Motor OCR de Windows con los idiomas instalados | Grabación de un área en Recortes; guarda allí el resultado. |
| Linux | Hyprland/Sway: área y pantalla con `grim` y `slurp`. KDE: `spectacle`. También admite `gnome-screenshot`/ `xfce4-screenshooter` donde estén disponibles. Si hace falta, usa el portal XDG interactivo: las opciones dependen del compositor. | Tesseract con paquetes de idioma opcionales `spa` y `eng`. | En Hyprland/Sway, instala `wf-recorder`; inicia desde la bandeja y usa **Detener grabación** para finalizar el archivo. |

No hay captura automática con desplazamiento. Si el escritorio Linux no muestra iconos de bandeja, inicia con `--editor`; los permisos y las funciones de grabación dependen del compositor. En macOS, la captura puede exigir autorización de **Grabación de pantalla y del audio del sistema**. La app no modifica ese permiso y no solicita acceso al micrófono para su grabación local.

### Privacidad

Sin cuenta, telemetría ni subida de imágenes. No abre un puerto de red, no sincroniza capturas y no se abre al iniciar sesión a menos que marques la opción en macOS. La captura, vídeo u OCR intermedios se guardan en una carpeta temporal privada dentro de `Downloads/IA-Temporal` y se eliminan al terminar normalmente. Si el proceso se interrumpe a la fuerza mientras captura, puede quedar esa carpeta temporal. Guardar no sobrescribe un archivo existente. En macOS no hay historial de imágenes: solo se conserva en memoria el último PNG de la sesión. El panel se construye al abrirlo y no se ejecutan comprobaciones continuas.

### Compilar y probar

Usa Rust estable y los [requisitos de Tauri 2](https://v2.tauri.app/start/prerequisites/) del sistema. La primera compilación descarga dependencias; la app compilada no las descarga ni necesita conexión.

```sh
cargo test --locked
node --test tests/*.test.mjs
cargo run --locked -- --editor  # abre el editor solo en Windows y Linux
```

En macOS, usa el paquete generado por `scripts/bundle-macos.sh /ruta/nueva/iNexoTools.app` para probar también Vision. Este script empaqueta una compilación local para uso personal. Esa compilación no es un instalador notarizado para redistribución. No se recomienda desactivar Gatekeeper. El resto de sistemas puede ejecutar su compilación local; las comprobaciones automatizadas no sustituyen una prueba de captura con una sesión gráfica real.

**Ajustes → Atajos de captura** permite elegir un atajo global de la app (macOS, Windows y Linux/X11); en Wayland se respeta el compositor. En macOS, la opción **⌘ ⇧ 3 · 4 · 5** sustituye a las capturas del sistema: ⌘⇧3 captura la pantalla principal, ⌘⇧4 un área y ⌘⇧5 abre el panel. Para que funcione, desactiva esos tres atajos en **Ajustes del Sistema → Teclado → Atajos de teclado… → Capturas de pantalla**; si no, macOS los atiende primero.

En macOS, al empezar a seleccionar un área, una ventana, texto o una grabación suena un «tink» y aparece un anillo bajo el cursor; al terminar la captura suena el obturador del sistema y la pantalla destella. Con **Reducir movimiento** activado, la animación se atenúa. Windows y Linux usan los avisos de su propio capturador. **Activar inicio automático** usa los Ítems de inicio de macOS. **Diagnóstico** distingue la autorización de captura del acceso a Descargas.

**Reciente → Repetir último modo** vuelve a abrir el tipo de captura anterior en macOS; en el modo área vuelves a seleccionar el rectángulo. **Abrir último PNG guardado** abre la última copia que hayas guardado desde el panel. **Capturar y censurar…** abre el editor solo para esa acción. Censurar sustituye los píxeles por un bloque opaco y descarta el historial de edición del documento; no modifica un original que ya exista.

### Reposo en macOS

En el menú superior de iNexoTools, abre **Reposo**. Puedes mantener el Mac
despierto 15 minutos, 1 hora, 2 horas, hasta una fecha y hora, indefinidamente o
mientras se ejecuta una app. Decide por separado si la pantalla puede apagarse.
El límite de batería inicial es 20 %; puedes ajustarlo o exigir alimentación
externa. Las sesiones manuales no se restauran al volver a abrir iNexoTools.

**Reglas y batería** permite elegir una regla: cargador, monitor externo, app,
disco montado, horario diario, descargas recientes, inactividad, CPU,
dispositivo USB, salida de audio, IP o DNS de la máquina. La regla de descargas
comprueba archivos parciales de los navegadores en Descargas y no detecta
transferencias en otras carpetas. El atajo opcional ⌘⌥⇧K alterna una hora de
actividad y reposo normal.

**Mantener disco externo activo** lee un byte cada minuto de un archivo que
elijas de un volumen externo local. No modifica archivos ni garantiza que la
carcasa del disco respete esta señal. No arranca al iniciar sesión.

AppleScript (macOS puede pedir permiso de automatización al emisor):

```applescript
tell application "iNexoTools"
    start awake 30
    awake is active
    stop awake
end tell
```

Las sesiones usan las APIs de reposo de usuario de macOS. iNexoTools no cambia
ajustes de energía del sistema ni anula el reposo al cerrar la tapa sin
monitor externo. No instala servicios privilegiados. La barra, el editor y la
captura de Windows y Linux no cambian en esta versión.

La compilación de macOS conserva los iconos del proyecto. Para usar otros
iconos solamente en una compilación personal, pasa `INEXO_APP_ICON` (ICNS) e
`INEXO_TRAY_ICON` (PNG de plantilla) a `scripts/bundle-macos.sh`. El selector
`INEXO_PERSONAL_CAN_THEME=1` añade las latas dibujadas a las cuatro pestañas
del panel sin cambiar los iconos de distribución.

### Capturas y grabación: herramientas locales en macOS

- **Captura con desplazamiento**: elige una ventana visible (macOS 14+),
  baja manualmente conservando al menos media pantalla de solapamiento y
  añade cada tramo. Puedes deshacer y copiar la imagen unida.
- **Capturar y censurar**: propone correos, teléfonos y matrículas españolas.
  Revisa las sugerencias y aplica únicamente las que marques. Sustituye los
  píxeles por un bloque opaco para que el PNG no conserve el dato tapado.
  Comprueba el resto de la imagen antes de compartirla.
- **Tabla a CSV** estima filas y columnas a partir de la imagen; revisa el
  resultado. **Leer QR** muestra el contenido sin abrirlo ni visitar enlaces.
- **Reposo** incluye los perfiles Descargas, Servidor y Juego. No cambian los
  ajustes globales de energía.
- **Reciente → Historial de capturas**: desactivado inicialmente. Si lo
  activas, conserva copias locales de imágenes copiadas con iNexoTools hasta
  siete días, 50 capturas o 96 MiB. Puedes borrar una o todas en cualquier
  momento. No toca archivos originales ni conserva vídeos.
- **Grabar → Solo una ventana** (macOS 15+): selecciona explícitamente una
  ventana. El micrófono está apagado inicialmente y el audio del sistema no
  se incluye. **Detener y guardar** crea un MP4 sin sobrescritura en Descargas;
  **Descartar** elimina la grabación. El sistema gestiona sus permisos.

Estas herramientas nuevas se distribuyen en la compilación nativa del Mac; no
implican compatibilidad equivalente en Windows o Linux.

### Procesos en el menú del Mac

En **Procesos** puedes consultar la CPU global y por proceso, la RAM aproximada
del Mac y la memoria residente por proceso, el intercambio, el espacio libre
del volumen y el estado térmico de macOS. El porcentaje de un proceso puede
superar 100 % al utilizar varios núcleos. El muestreo se activa solo mientras se
ve esa pestaña; puedes pausarlo. Busca por nombre o PID y ordena por CPU, RAM,
nombre o PID. **Todos** permite consultar también los procesos de otros
usuarios y del sistema, en solo lectura.

**Finalizar** pide a una aplicación que se cierre o envía SIGTERM a un
proceso, según el caso. **Forzar** envía SIGKILL después de confirmar. No usa
privilegios de administrador; verifica la identidad, el momento de inicio y
el usuario del proceso, y protege procesos del sistema y la propia app.


### Ajustes de Mac (0.9)

La pestaña **Mac** del panel de la barra incluye Maximizar ventana activa,
Maximizar todas, Ordenar por tipo (por pantalla) y Deshacer; solo actúa en
ventanas normales visibles, no minimizadas ni en pantalla completa. El
ajuste se hace al pulsar y no necesita grabación de pantalla. Ordenar agrupa
navegadores, lectura, notas/correo y chat.

También incluye corte y pegado de archivos Finder (⌘X, ⌘V), rueda
clásica para ratones discretos, aparición instantánea del Dock ya oculto
y tamaño adaptado a la pantalla. Los interruptores están apagados al inicio
por defecto. Los ajustes del Dock permiten restaurar los valores previos;
cambiar uno puede recargar brevemente el Dock. Accesibilidad se solicita
solo desde el control de permisos para ventanas o entrada. No conviene
activar las mismas correcciones en dos apps.

Implementación propia, inspirada en [Simple Mac Fixes](https://github.com/apotenza92/simple-mac-fixes).
Esta versión no replica las miniaturas del Dock, la modificación del botón
verde, Hyper, el cambio de Spaces ni el control avanzado de brillo/audio.
