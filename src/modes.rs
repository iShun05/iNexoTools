use super::*;
use std::io::Cursor;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Area,
    Window,
    Full,
    Delay,
    Ocr,
    Toolbar,
    Free,
}
impl Mode {
    pub fn from(id: &str) -> Result<Self, String> {
        Ok(match id {
            "area" => Self::Area,
            "window" => Self::Window,
            "full" => Self::Full,
            "delay" => Self::Delay,
            "ocr" => Self::Ocr,
            "toolbar" => Self::Toolbar,
            "free" => Self::Free,
            _ => return Err("Modo de captura desconocido.".into()),
        })
    }
}

#[cfg(target_os = "windows")]
fn snipping(uri: &str) -> Result<bool, String> {
    let mut c = super::powershell()?;
    c.args([
        "-NoProfile",
        "-NonInteractive",
        "-Command",
        "Start-Process -FilePath $env:INEXO_SNIP_URI -ErrorAction Stop",
    ])
    .env("INEXO_SNIP_URI", uri);
    run(c)
}

#[tauri::command]
pub async fn native_capture(window: tauri::WebviewWindow, mode: String) -> Result<String, String> {
    let mode = Mode::from(&mode)?;
    window.hide().map_err(|e| e.to_string())?;
    let result = tauri::async_runtime::spawn_blocking(move || {
        std::thread::sleep(std::time::Duration::from_millis(350));
        #[cfg(target_os = "macos")]
        {
            if mode != Mode::Toolbar {
                return Err("Usa el selector del editor para este modo.".into());
            }
            let mut c = Command::new("/usr/sbin/screencapture");
            c.args(["-i", "-U", "-p"]);
            if !run(c)? {
                return Err("Captura del sistema cancelada.".into());
            }
            return Ok("La barra del sistema gestiona el archivo y sus opciones.".into());
        }
        #[cfg(target_os = "windows")]
        {
            let uri = match mode {
                Mode::Area | Mode::Ocr => {
                    "ms-screenclip://capture/image?rectangle&user-agent=iNexoTools"
                }
                Mode::Window => "ms-screenclip://capture/image?window&user-agent=iNexoTools",
                Mode::Free => "ms-screenclip://capture/image?freeform&user-agent=iNexoTools",
                Mode::Toolbar => "ms-screenclip:",
                _ => return Err("Modo nativo no disponible.".into()),
            };
            if !snipping(uri)? {
                return Err("No se pudo abrir Recortes de Windows.".into());
            }
            Ok(
                "Cuando acabes, abre el editor y pulsa Pegar o importa el archivo de Recortes."
                    .into(),
            )
        }
        #[cfg(target_os = "linux")]
        {
            let _ = mode;
            Err("Usa la función de captura de tu escritorio o importa una imagen.".into())
        }
    })
    .await;
    #[cfg(target_os = "macos")]
    show(&window);
    let status = result.map_err(|e| e.to_string())?;
    if status.is_err() {
        show(&window);
    }
    status
}

#[tauri::command]
pub async fn recognize(data: Vec<u8>) -> Result<String, String> {
    valid_png(&data)?;
    tauri::async_runtime::spawn_blocking(move || {
        let folder = tempfile::Builder::new()
            .prefix("iNexoOCR-")
            .tempdir_in(capture_folder()?)
            .map_err(|e| e.to_string())?;
        let image = folder.path().join("ocr.png");
        fs::write(&image, data).map_err(|e| e.to_string())?;
        let out = ocr_system(&image)?;
        if out.trim().is_empty() {
            return Err("No se detectó texto en la imagen.".into());
        }
        Ok(out)
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg(target_os = "macos")]
fn ocr_system(p: &Path) -> Result<String, String> {
    let executable = std::env::current_exe().map_err(|e| e.to_string())?;
    let helper = executable.with_file_name("inexo-vision");
    let o = Command::new(helper)
        .arg(p)
        .output()
        .map_err(|e| format!("Falta el lector Vision de la compilación macOS: {e}"))?;
    if !o.status.success() {
        return Err("Vision no pudo leer esa imagen.".into());
    }
    Ok(String::from_utf8_lossy(&o.stdout).trim().into())
}
#[cfg(target_os = "linux")]
fn ocr_system(p: &Path) -> Result<String, String> {
    let l = Command::new("tesseract")
        .arg("--list-langs")
        .output()
        .map_err(|_| "Instala Tesseract y los idiomas spa/eng para usar OCR local.")?;
    let available = String::from_utf8_lossy(&l.stdout);
    let selected = ["spa", "eng"]
        .into_iter()
        .filter(|x| available.lines().any(|a| a.trim() == *x))
        .collect::<Vec<_>>()
        .join("+");
    let mut c = Command::new("tesseract");
    c.arg(p).arg("stdout");
    if !selected.is_empty() {
        c.args(["-l", &selected]);
    }
    let o = c.output().map_err(|e| e.to_string())?;
    if !o.status.success() {
        return Err("Tesseract no pudo leer esa imagen.".into());
    }
    Ok(String::from_utf8_lossy(&o.stdout).trim().into())
}
#[cfg(target_os = "windows")]
fn ocr_system(p: &Path) -> Result<String, String> {
    let script = include_str!("../scripts/ocr-windows.ps1");
    let o = super::powershell()?
        .args(["-NoProfile", "-NonInteractive", "-Command", script])
        .env("INEXO_OCR_IMAGE", p)
        .output()
        .map_err(|e| e.to_string())?;
    if !o.status.success() {
        return Err(
            "Windows OCR no pudo leer la imagen. Comprueba los idiomas OCR instalados.".into(),
        );
    }
    Ok(String::from_utf8_lossy(&o.stdout).trim().into())
}

#[tauri::command]
pub fn paste_image() -> Result<Response, String> {
    let mut c = arboard::Clipboard::new().map_err(|e| e.to_string())?;
    let bitmap = c
        .get_image()
        .map_err(|_| "El portapapeles no contiene una imagen.")?;
    if bitmap.width.saturating_mul(bitmap.height) > 40_000_000 {
        return Err("La imagen del portapapeles supera 40 megapíxeles.".into());
    }
    let img = image::RgbaImage::from_raw(
        bitmap.width as u32,
        bitmap.height as u32,
        bitmap.bytes.into_owned(),
    )
    .ok_or("Imagen de portapapeles inválida.")?;
    let mut png = Cursor::new(Vec::new());
    img.write_to(&mut png, image::ImageFormat::Png)
        .map_err(|e| e.to_string())?;
    let data = png.into_inner();
    valid_png(&data)?;
    Ok(Response::new(data))
}

#[tauri::command]
pub fn copy_text(
    text: String,
    clipboard: tauri::State<'_, std::sync::Mutex<Option<arboard::Clipboard>>>,
) -> Result<(), String> {
    if text.len() > 512 * 1024 {
        return Err("El texto supera el límite.".into());
    }
    let mut slot = clipboard
        .lock()
        .map_err(|_| "Portapapeles no disponible.")?;
    if slot.is_none() {
        *slot = Some(arboard::Clipboard::new().map_err(|e| e.to_string())?);
    }
    slot.as_mut()
        .unwrap()
        .set_text(text)
        .map_err(|e| e.to_string())
}

#[cfg(target_os = "linux")]
static LINUX_RECORDER: AtomicBool = AtomicBool::new(false);
#[cfg(target_os = "linux")]
static RECORDER: std::sync::Mutex<Option<std::process::Child>> = std::sync::Mutex::new(None);

#[cfg(not(target_os = "macos"))]
pub fn stop_recording() -> Result<(), String> {
    #[cfg(target_os = "linux")]
    {
        let mut state = RECORDER.lock().map_err(|_| "Grabación no disponible.")?;
        let Some(child) = state.as_mut() else {
            return Ok(());
        };
        if child.try_wait().map_err(|e| e.to_string())?.is_some() {
            return Ok(());
        }
        if !Command::new("/bin/kill")
            .arg("-INT")
            .arg(child.id().to_string())
            .status()
            .map_err(|e| e.to_string())?
            .success()
        {
            return Err("No se pudo finalizar wf-recorder.".into());
        }
    }
    Ok(())
}

static VIDEO_ACTIVE: AtomicBool = AtomicBool::new(false);
pub fn video_busy() -> bool {
    VIDEO_ACTIVE.load(Ordering::Acquire)
}
struct VideoGuard;
impl Drop for VideoGuard {
    fn drop(&mut self) {
        VIDEO_ACTIVE.store(false, Ordering::Release);
    }
}

#[tauri::command]
pub async fn record(window: tauri::WebviewWindow, whole: bool) -> Result<String, String> {
    #[cfg(target_os = "macos")]
    if crate::pin::native_capture_busy() || crate::BUSY.load(Ordering::Acquire) {
        return Err("Termina primero la otra captura de iNexoTools.".into());
    }
    if VIDEO_ACTIVE.swap(true, Ordering::AcqRel) {
        return Err("Ya hay una grabación abierta.".into());
    }
    let _guard = VideoGuard;
    window.hide().map_err(|e| e.to_string())?;
    #[cfg(target_os = "windows")]
    {
        let _ = whole;
        let r = tauri::async_runtime::spawn_blocking(|| {
            snipping(
                "ms-screenclip://capture/video?user-agent=iNexoTools&enabledModes=RectangleRecord",
            )
        })
        .await
        .map_err(|e| e.to_string())?;
        return match r {
            Ok(true) => Ok("Guarda el vídeo en Recortes de Windows.".into()),
            _ => {
                show(&window);
                Err("No se pudo abrir la grabación de Recortes de Windows.".into())
            }
        };
    }
    #[cfg(not(target_os = "windows"))]
    {
        #[cfg(target_os = "macos")]
        let extension = "mov";
        #[cfg(target_os = "linux")]
        let extension = "mp4";
        let app = window.app_handle().clone();
        let reply = tauri::async_runtime::spawn_blocking(move || {
            let Some(file) = app
                .dialog()
                .file()
                .add_filter("Vídeo", &[extension])
                .set_file_name(format!("grabacion.{extension}"))
                .blocking_save_file()
            else {
                return Ok::<Option<PathBuf>, String>(None);
            };
            let dst = file.into_path().map_err(|e| e.to_string())?;
            if dst.exists() {
                return Err("Elige otro nombre: no se sobrescriben archivos.".into());
            }
            Ok(Some(dst))
        })
        .await
        .map_err(|e| e.to_string())?;
        let dst = match reply {
            Ok(Some(dst)) => dst,
            Ok(None) => {
                show(&window);
                return Err("Grabación cancelada.".into());
            }
            Err(e) => {
                show(&window);
                return Err(e);
            }
        };
        let result = tauri::async_runtime::spawn_blocking(move || record_to(&dst, whole))
            .await
            .map_err(|e| e.to_string())?;
        show(&window);
        result
    }
}
#[cfg(target_os = "macos")]
pub async fn mac_record(app: tauri::AppHandle, whole: bool) -> Result<(), String> {
    if VIDEO_ACTIVE.swap(true, Ordering::AcqRel) {
        return Err("Ya hay una grabación abierta.".into());
    }
    let _guard = VideoGuard;
    let dst = tauri::async_runtime::spawn_blocking(move || {
        app.dialog()
            .file()
            .add_filter("Vídeo", &["mov"])
            .set_file_name("grabacion.mov")
            .blocking_save_file()
    })
    .await
    .map_err(|e| e.to_string())?;
    let Some(dst) = dst else {
        return Ok(());
    };
    let dst = dst.into_path().map_err(|e| e.to_string())?;
    if dst.exists() {
        return Err("Ya hay un archivo con ese nombre. Elige otro.".into());
    }
    tauri::async_runtime::spawn_blocking(move || record_to(&dst, whole))
        .await
        .map_err(|e| e.to_string())??;
    Ok(())
}

#[cfg(not(target_os = "windows"))]
fn save_video(from: &Path, to: &Path) -> Result<String, String> {
    let mut input = fs::File::open(from).map_err(|_| "No se produjo un vídeo.")?;
    if input.metadata().map_err(|e| e.to_string())?.len() == 0 {
        return Err("La grabación está vacía.".into());
    }
    let mut output = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(to)
        .map_err(|e| format!("No se pudo guardar el vídeo: {e}"))?;
    if let Err(e) = std::io::copy(&mut input, &mut output) {
        drop(output);
        let _ = fs::remove_file(to);
        return Err(e.to_string());
    }
    Ok("Grabación guardada.".into())
}
#[cfg(target_os = "macos")]
fn record_to(dst: &Path, whole: bool) -> Result<String, String> {
    let d = tempfile::Builder::new()
        .prefix("iNexoVideo-")
        .tempdir_in(capture_folder()?)
        .map_err(|e| e.to_string())?;
    let file = d.path().join("grabacion.mov");
    let mut c = Command::new("/usr/sbin/screencapture");
    if whole {
        c.args(["-v", "-m", "-x"]);
    } else {
        c.args(["-i", "-U", "-Jvideo", "-x"]);
    }
    c.arg(&file);
    if !run(c)? {
        return Err("Grabación cancelada o sin permiso de captura.".into());
    }
    save_video(&file, dst)
}
#[cfg(target_os = "linux")]
fn record_to(dst: &Path, whole: bool) -> Result<String, String> {
    if LINUX_RECORDER.swap(true, Ordering::AcqRel) {
        return Err("Ya hay una grabación activa.".into());
    }
    struct Guard;
    impl Drop for Guard {
        fn drop(&mut self) {
            LINUX_RECORDER.store(false, Ordering::Release);
        }
    }
    let _guard = Guard;
    let d = tempfile::Builder::new()
        .prefix("iNexoVideo-")
        .tempdir_in(capture_folder()?)
        .map_err(|e| e.to_string())?;
    let file = d.path().join("grabacion.mp4");
    let mut c = Command::new("wf-recorder");
    if !whole {
        let r = Command::new("slurp")
            .output()
            .map_err(|_| "Instala slurp para seleccionar una zona.")?;
        if !r.status.success() {
            return Err("Grabación cancelada.".into());
        }
        c.args(["-g", String::from_utf8_lossy(&r.stdout).trim()]);
    }
    c.arg("-f")
        .arg(&file)
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    *RECORDER.lock().map_err(|_| "Grabación no disponible.")? = Some(
        c.spawn()
            .map_err(|_| "Instala wf-recorder para grabar en Hyprland/Sway.")?,
    );
    loop {
        {
            let mut guard = RECORDER.lock().map_err(|_| "Grabación no disponible.")?;
            let Some(process) = guard.as_mut() else { break };
            if process.try_wait().map_err(|e| e.to_string())?.is_some() {
                *guard = None;
                break;
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(200));
    }
    save_video(&file, dst)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn mode_whitelist() {
        assert!(Mode::from("toolbar").is_ok());
        assert!(Mode::from("script").is_err());
    }
}
