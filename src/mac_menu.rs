use super::*;
use tauri::{App, AppHandle};
use tauri_plugin_dialog::MessageDialogKind;

pub fn menu(app: &App) -> tauri::Result<Menu<tauri::Wry>> {
    let item = |id, text| MenuItem::with_id(app, id, text, true, None::<&str>);
    let area = item("copy-area", "Copiar recorte de área")?;
    let by_window = item("copy-window", "Copiar ventana")?;
    let full = item("copy-full", "Copiar pantalla principal")?;
    let delay = item("copy-delay", "Copiar pantalla en 5 s")?;
    let save = item("save-area", "Guardar recorte en PNG…")?;
    let native = item("toolbar", "Barra de captura de macOS…")?;
    let capture = Submenu::with_items(
        app,
        "Más capturas",
        true,
        &[&by_window, &full, &delay, &save, &native],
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
        "copy-area" | "save-area" => Mode::Area,
        "copy-window" => Mode::Window,
        "copy-full" => Mode::Full,
        "copy-delay" => Mode::Delay,
        "ocr-copy" => Mode::Ocr,
        "toolbar" => Mode::Toolbar,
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
    if mode == Mode::Toolbar {
        tauri::async_runtime::spawn_blocking(|| {
            let mut c = Command::new("/usr/sbin/screencapture");
            c.args(["-i", "-U", "-p"]);
            run(c)
        })
        .await
        .map_err(|e| e.to_string())??;
        return Ok(());
    }
    let bytes = tauri::async_runtime::spawn_blocking(move || {
        std::thread::sleep(std::time::Duration::from_millis(250));
        image_bytes(mode)
    })
    .await
    .map_err(|e| e.to_string())??;
    match id {
        "save-area" => {
            save_png(app.clone(), bytes).await?;
        }
        "ocr-copy" => {
            let value = modes::recognize(bytes).await?;
            modes::copy_text(value, app.state())?;
        }
        _ => copy_png(bytes, app.state())?,
    }
    Ok(())
}
