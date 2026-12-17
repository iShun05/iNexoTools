use super::*;
use std::sync::Arc;
use tauri::{App, AppHandle};
use tauri_plugin_dialog::MessageDialogKind;

#[derive(Default)]
pub struct Recent {
    mode: Option<String>,
    image: Option<Arc<Vec<u8>>>,
    file: Option<PathBuf>,
}

pub fn panel_flags(app: &AppHandle) -> i32 {
    let mut flags = 0;
    if let Ok(recent) = app.state::<std::sync::Mutex<Recent>>().lock() {
        if recent.image.is_some() {
            flags |= 1;
        }
        if recent.file.as_ref().is_some_and(|p| p.is_file()) {
            flags |= 2;
        }
    }
    if pin::login(-1) == Ok(1) {
        flags |= 4;
    }
    flags
}

struct LoginMenu(tauri::menu::CheckMenuItem<tauri::Wry>);

pub fn menu(app: &App) -> tauri::Result<Menu<tauri::Wry>> {
    app.manage(std::sync::Mutex::new(Recent::default()));
    let item = |id, text| MenuItem::with_id(app, id, text, true, None::<&str>);
    let area = item("save-area", "Capturar área…")?;
    let window = item("save-window", "Capturar ventana…")?;
    let full = item("save-full", "Pantalla principal")?;
    let delay = item("save-delay", "Pantalla principal en 5 s")?;
    let scroll = item("scroll-capture", "Captura con desplazamiento…")?;
    let history = item("capture-history", "Historial de capturas…")?;
    let local_editor = item("local-editor", "Abrir editor de capturas…")?;
    let repeat = item("repeat", "Repetir último modo")?;
    let copy = item("copy-last", "Copiar última captura")?;
    let save = item("save-last", "Guardar última en Descargas")?;
    let last = item("last", "Abrir última guardada")?;
    let reveal = item("downloads", "Abrir Descargas")?;
    let divider = PredefinedMenuItem::separator(app)?;
    let capture = Submenu::with_items(
        app,
        "Más capturas",
        true,
        &[
            &window,
            &full,
            &delay,
            &scroll,
            &divider,
            &repeat,
            &copy,
            &save,
            &last,
            &reveal,
            &history,
            &local_editor,
        ],
    )?;
    let ocr = item("ocr-copy", "Copiar texto de un área…")?;
    let redact = item("redact-area", "Capturar y censurar…")?;
    let csv = item("csv-area", "Tabla a CSV…")?;
    let qr = item("qr-area", "Leer QR…")?;
    let area_video = item("record", "Seleccionar área…")?;
    let full_video = item("record-full", "Pantalla principal…")?;
    let window_video = item("record-window", "Solo una ventana…")?;
    let video = Submenu::with_items(
        app,
        "Grabación",
        true,
        &[&area_video, &full_video, &window_video],
    )?;
    let note = item("note", "Nota flotante")?;
    let pin = item("pin-window", "Vista en directo de ventana…")?;
    let clear = item("pin-clear", "Cerrar vista en directo")?;
    let floating = Submenu::with_items(app, "Ventanas flotantes", true, &[&note, &pin, &clear])?;
    let tools_sep = PredefinedMenuItem::separator(app)?;
    let settings_sep = PredefinedMenuItem::separator(app)?;
    let permission = item("permissions", "Permiso de captura…")?;
    let diagnostics = item("diagnostics", "Diagnóstico…")?;
    let login = tauri::menu::CheckMenuItem::with_id(
        app,
        "login",
        "Abrir al iniciar sesión",
        true,
        pin::login(-1) == Ok(1),
        None::<&str>,
    )?;
    app.manage(LoginMenu(login.clone()));
    let shortcuts = shortcuts::menu(app)?;
    let settings = Submenu::with_items(
        app,
        "Preferencias",
        true,
        &[&login, &shortcuts, &permission, &diagnostics],
    )?;
    let quit = item("quit", "Salir de iNexoTools")?;
    Menu::with_items(
        app,
        &[
            &area,
            &capture,
            &video,
            &tools_sep,
            &ocr,
            &redact,
            &csv,
            &qr,
            &floating,
            &settings_sep,
            &settings,
            &quit,
        ],
    )
}

pub(crate) fn alert(app: &AppHandle, message: &str) {
    app.dialog()
        .message(message)
        .title("iNexoTools")
        .kind(MessageDialogKind::Info)
        .show(|_| {});
}

pub fn dispatch(app: &AppHandle, id: &str) {
    if let Some(result) = shortcuts::choose(app, id) {
        alert(app, &result.unwrap_or_else(|e| e));
        return;
    }
    if id == "repeat" {
        let recent = app
            .state::<std::sync::Mutex<Recent>>()
            .lock()
            .ok()
            .and_then(|r| r.mode.clone());
        if let Some(id) = recent {
            dispatch(app, &id);
        } else {
            alert(app, "Todavía no has hecho ninguna captura en esta sesión.");
        }
        return;
    }
    if id == "login" {
        let result = pin::login(-1).and_then(|status| {
            pin::login(match status {
                1 => 0,
                0 | -1 => 1,
                2 => 2,
                _ => -1,
            })
        });
        let _ = app.state::<LoginMenu>().0.set_checked(result == Ok(1));
        let message = match result {
            Ok(1) | Ok(0) => return,
            Ok(2) => "macOS necesita que apruebes iNexoTools en Ítems de inicio.",
            _ => {
                let _ = pin::login(2);
                "Puedes gestionar el inicio automático en Ítems de inicio de macOS."
            }
        };
        alert(app, message);
        return;
    }
    if matches!(id, "scroll-capture" | "record-window" | "capture-history") {
        if id != "capture-history"
            && (BUSY.load(Ordering::Acquire) || modes::video_busy() || pin::native_capture_busy())
        {
            alert(app, "Termina primero la otra captura o grabación.");
        } else if let Err(e) = pin::native_tool(id) {
            alert(app, e);
        }
        return;
    }
    if matches!(id, "redact-area" | "csv-area" | "qr-area" | "local-editor") {
        if let Err(e) = open_capture_editor(app, id) {
            alert(app, &e);
        }
        return;
    }
    let result = match id {
        "pin-window" => Some(pin::choose()),
        "pin-clear" => Some(pin::clear()),
        "note" => Some(pin::note()),
        "permissions" => Some(pin::prefs()),
        _ => None,
    };
    if let Some(result) = result {
        if let Err(e) = result {
            alert(app, e);
        }
        return;
    }
    let id = id.to_owned();
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        if let Err(error) = task(&app, &id).await {
            if !error.starts_with("Captura cancelada") && !error.starts_with("Grabación cancelada")
            {
                alert(&app, &error);
            }
        }
    });
}

fn open_capture_editor(app: &AppHandle, action: &str) -> Result<(), String> {
    if BUSY.load(Ordering::Acquire) || modes::video_busy() || pin::native_capture_busy() {
        return Err("Termina primero la otra captura o grabación.".into());
    }
    if action != "local-editor" && !pin::allowed()? {
        pin::prefs()?;
        return Err("Activa iNexoTools en Grabación de pantalla antes de capturar.".into());
    }
    if let Some(w) = app.get_webview_window("main") {
        if action == "local-editor" {
            show(&w);
            return Ok(());
        }
        return w.emit("tray-action", action).map_err(|e| e.to_string());
    }
    let config = app
        .config()
        .app
        .windows
        .iter()
        .find(|w| w.label == "main")
        .ok_or("Falta configuración de edición")?;
    let script = match action {
        "csv-area" => "window.__INEXO_START = 'csv-area';",
        "qr-area" => "window.__INEXO_START = 'qr-area';",
        "local-editor" => "",
        _ => "window.__INEXO_START = 'redact-area';",
    };
    let editor = tauri::WebviewWindowBuilder::from_config(app, config)
        .map_err(|e| e.to_string())?
        .initialization_script(script)
        .build()
        .map_err(|e| e.to_string())?;
    if action == "local-editor" {
        show(&editor);
    }
    Ok(())
}

async fn task(app: &AppHandle, id: &str) -> Result<(), String> {
    if id == "diagnostics" {
        let screen = match pin::allowed() {
            Ok(true) => "Autorizada",
            Ok(false) => "Sin autorización. Actívala en Preferencias → Permiso de captura.",
            Err(_) => "No se pudo consultar en esta instalación.",
        };
        let folder = app.path().download_dir().ok().and_then(|p| {
            let path = p.join("IA-Temporal");
            fs::create_dir_all(&path).ok()?;
            tempfile::Builder::new()
                .prefix("iNexoCheck-")
                .tempfile_in(path)
                .ok()
        });
        let downloads = if folder.is_some() {
            "Escritura disponible"
        } else {
            "Sin acceso de escritura"
        };
        drop(folder);
        let login = match pin::login(-1) {
            Ok(1) => "Activado",
            Ok(2) => "Pendiente de aprobación en Ítems de inicio",
            Ok(0) => "Desactivado",
            _ => "No disponible",
        };
        alert(app, &format!("Grabación de pantalla: {screen}\nDescargas: {downloads}\nInicio de sesión: {login}"));
        return Ok(());
    }
    if matches!(id, "copy-last" | "save-last") {
        let bytes = app
            .state::<std::sync::Mutex<Recent>>()
            .lock()
            .map_err(|_| "No se pudo consultar la captura reciente.")?
            .image
            .clone()
            .ok_or("Todavía no hay una captura que puedas copiar o guardar.")?;
        if id == "copy-last" {
            return pin::copy_png(bytes.as_slice());
        }
        let downloads = app
            .path()
            .download_dir()
            .map_err(|e| format!("No se encontró Descargas: {e}"))?;
        let saved = tauri::async_runtime::spawn_blocking(move || {
            save_download(&downloads, &timestamp(), bytes.as_slice())
        })
        .await
        .map_err(|e| e.to_string())??;
        alert(
            app,
            &format!(
                "Guardada en Descargas: {}",
                saved
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("Captura PNG")
            ),
        );
        app.state::<std::sync::Mutex<Recent>>()
            .lock()
            .map_err(|_| "No se pudo actualizar la captura reciente.")?
            .file = Some(saved);
        return Ok(());
    }

    if id == "last" || id == "downloads" {
        let path = if id == "downloads" {
            app.path().download_dir().ok()
        } else {
            app.state::<std::sync::Mutex<Recent>>()
                .lock()
                .ok()
                .and_then(|r| r.file.clone())
        }
        .filter(|p| p.exists())
        .ok_or("No hay una captura reciente disponible.")?;
        let mut open = Command::new("/usr/bin/open");
        open.arg(path);
        if run(open)? {
            return Ok(());
        }
        return Err("No se pudo abrir en el Finder o en Vista Previa.".into());
    }

    let mode = match id {
        "save-area" => Mode::Area,
        "save-window" => Mode::Window,
        "save-full" => Mode::Full,
        "save-delay" => Mode::Delay,
        "ocr-copy" => Mode::Ocr,
        "record" | "record-full" => Mode::Area,
        _ => return Ok(()),
    };
    if !pin::allowed()? {
        pin::prefs()?;
        return Err("Falta permiso de grabación de pantalla. Activa iNexoTools en Ajustes y vuelve a abrirlo si macOS te lo pide.".into());
    }
    if pin::native_capture_busy() || BUSY.swap(true, Ordering::AcqRel) {
        return Err("Ya hay una captura o grabación abierta.".into());
    }
    let _work = Work;
    if matches!(id, "save-area" | "save-window" | "ocr-copy" | "record") {
        pin::feedback(0);
    }
    if matches!(id, "record" | "record-full") {
        return modes::mac_record(app.clone(), id == "record-full").await;
    }
    let bytes = tauri::async_runtime::spawn_blocking(move || {
        std::thread::sleep(std::time::Duration::from_millis(250));
        image_bytes(mode)
    })
    .await
    .map_err(|e| e.to_string())??;
    pin::feedback(1);
    if id == "ocr-copy" {
        let value = modes::recognize(bytes).await?;
        modes::copy_text(value, app.state())?;
    } else {
        let bytes = Arc::new(bytes);
        let clipboard = pin::copy_png(bytes.as_slice());
        let state = app.state::<std::sync::Mutex<Recent>>();
        let mut recent = state
            .lock()
            .map_err(|_| "No se pudo guardar la captura en memoria.")?;
        recent.mode = Some(id.to_owned());
        recent.image = Some(bytes);
        clipboard?;
    }
    Ok(())
}

pub(crate) fn timestamp() -> String {
    Command::new("/bin/date")
        .arg("+%Y-%m-%d_%H-%M-%S")
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_owned())
        .filter(|s| {
            s.len() == 19
                && s.bytes()
                    .all(|c| c.is_ascii_digit() || c == b'-' || c == b'_')
        })
        .unwrap_or_else(|| {
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs()
                .to_string()
        })
}

pub(crate) fn save_download(dir: &Path, stamp: &str, data: &[u8]) -> Result<PathBuf, String> {
    use std::io::Write;
    let staging = dir.join("IA-Temporal");
    fs::create_dir_all(&staging).map_err(|e| e.to_string())?;
    let mut file = tempfile::Builder::new()
        .prefix("iNexoPNG-")
        .tempfile_in(staging)
        .map_err(|e| e.to_string())?;
    file.write_all(data).map_err(|e| e.to_string())?;
    for n in 0..1000 {
        let name = if n == 0 {
            format!("Captura-{stamp}.png")
        } else {
            format!("Captura-{stamp}-{n}.png")
        };
        let dst = dir.join(name);
        match file.persist_noclobber(&dst) {
            Ok(_) => return Ok(dst),
            Err(e) if e.error.kind() == std::io::ErrorKind::AlreadyExists => {
                file = e.file;
            }
            Err(e) => return Err(format!("No se pudo guardar en Descargas: {}", e.error)),
        }
    }
    Err("No se encontró un nombre libre en Descargas.".into())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn starts_without_any_capture_or_saved_copy() {
        let recent = Recent::default();
        assert!(recent.mode.is_none());
        assert!(recent.image.is_none());
        assert!(recent.file.is_none());
    }
    #[test]
    fn downloads_never_overwrites() {
        let d = tempfile::tempdir().unwrap();
        let a = save_download(d.path(), "2026-01-02_03-04-05", b"uno").unwrap();
        let b = save_download(d.path(), "2026-01-02_03-04-05", b"dos").unwrap();
        assert_ne!(a, b);
        assert_eq!(fs::read(a).unwrap(), b"uno");
        assert_eq!(fs::read(b).unwrap(), b"dos");
        assert_eq!(
            fs::read_dir(d.path().join("IA-Temporal")).unwrap().count(),
            0
        );
    }
}
