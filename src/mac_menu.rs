use super::*;
use tauri::{App, AppHandle};
use tauri_plugin_dialog::MessageDialogKind;

pub fn menu(app: &App) -> tauri::Result<Menu<tauri::Wry>> {
    let item = |id, text| MenuItem::with_id(app, id, text, true, None::<&str>);
    let area = item("save-area", "Capturar área")?;
    let by_window = item("save-window", "Capturar ventana")?;
    let full = item("save-full", "Capturar pantalla principal")?;
    let delay = item("save-delay", "Capturar pantalla en 5 s")?;
    let capture = Submenu::with_items(
        app,
        "Más capturas → Descargas",
        true,
        &[&by_window, &full, &delay],
    )?;
    let ocr = item("ocr-copy", "Copiar texto de un área")?;
    let note = item("note", "Abrir nota flotante")?;
    let pin = item("pin-window", "Mostrar ventana como vista en directo…")?;
    let clear = item("pin-clear", "Cerrar vista en directo")?;
    let floating = Submenu::with_items(app, "Paneles flotantes", true, &[&note, &pin, &clear])?;
    let region_video = item("record", "Grabar un área…")?;
    let full_video = item("record-full", "Grabar pantalla principal…")?;
    let video = Submenu::with_items(app, "Grabar vídeo", true, &[&region_video, &full_video])?;
    let sep = PredefinedMenuItem::separator(app)?;
    let permission = item("permissions", "Permiso de captura…")?;
    let quit = item("quit", "Salir de iNexoTools")?;
    Menu::with_items(
        app,
        &[
            &area,
            &capture,
            &ocr,
            &video,
            &floating,
            &sep,
            &permission,
            &quit,
        ],
    )
}

fn alert(app: &AppHandle, message: &str) {
    app.dialog()
        .message(message)
        .title("iNexoTools")
        .kind(MessageDialogKind::Info)
        .show(|_| {});
}

pub fn dispatch(app: &AppHandle, id: &str) {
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

async fn task(app: &AppHandle, id: &str) -> Result<(), String> {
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
        return Ok(());
    }
    if BUSY.swap(true, Ordering::AcqRel) {
        return Err("Ya hay una captura o grabación abierta.".into());
    }
    let _work = Work;
    if matches!(id, "record" | "record-full") {
        return modes::mac_record(app.clone(), id == "record-full").await;
    }
    let bytes = tauri::async_runtime::spawn_blocking(move || {
        std::thread::sleep(std::time::Duration::from_millis(250));
        image_bytes(mode)
    })
    .await
    .map_err(|e| e.to_string())??;
    if id == "ocr-copy" {
        let value = modes::recognize(bytes).await?;
        modes::copy_text(value, app.state())?;
    } else {
        valid_png(&bytes)?;
        let downloads = app
            .path()
            .download_dir()
            .map_err(|e| format!("No se encontró Descargas: {e}"))?;
        tauri::async_runtime::spawn_blocking(move || {
            let stamp = Command::new("/bin/date")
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
                });
            save_download(&downloads, &stamp, &bytes)
        })
        .await
        .map_err(|e| e.to_string())??;
    }
    Ok(())
}

fn save_download(dir: &Path, stamp: &str, data: &[u8]) -> Result<PathBuf, String> {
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
