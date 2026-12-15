use super::*;
use tauri_plugin_global_shortcut::{GlobalShortcutExt, ShortcutState};

#[cfg(target_os = "macos")]
const PRESETS: [&str; 2] = ["Super+Alt+Shift+4", "Ctrl+Alt+Shift+4"];
#[cfg(not(target_os = "macos"))]
const PRESETS: [&str; 2] = ["Ctrl+Alt+Shift+4", "Ctrl+Alt+Shift+F8"];
#[cfg(target_os = "macos")]
const LABELS: [&str; 2] = ["⌘ ⌥ ⇧ 4", "⌃ ⌥ ⇧ 4"];
#[cfg(not(target_os = "macos"))]
const LABELS: [&str; 2] = ["Ctrl + Alt + Mayús + 4", "Ctrl + Alt + Mayús + F8"];

pub fn supported() -> bool {
    !cfg!(target_os = "linux") || std::env::var_os("WAYLAND_DISPLAY").is_none()
}
fn config(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    Ok(app
        .path()
        .app_config_dir()
        .map_err(|e| e.to_string())?
        .join("shortcut"))
}
fn selected(app: &tauri::AppHandle) -> usize {
    config(app)
        .ok()
        .and_then(|p| fs::read_to_string(p).ok())
        .and_then(|s| s.trim().parse::<usize>().ok())
        .filter(|n| *n <= 2)
        .unwrap_or(0)
}
pub fn menu(app: &tauri::App) -> tauri::Result<Submenu<tauri::Wry>> {
    let labels = if supported() {
        LABELS
    } else {
        ["No disponible en Wayland", "Configúralo en el compositor"]
    };
    let a = MenuItem::with_id(app, "shortcut-1", labels[0], supported(), None::<&str>)?;
    let b = MenuItem::with_id(app, "shortcut-2", labels[1], supported(), None::<&str>)?;
    let off = MenuItem::with_id(app, "shortcut-0", "Desactivar", supported(), None::<&str>)?;
    Submenu::with_items(app, "Atajo para capturar un área", true, &[&a, &b, &off])
}
fn register(app: &tauri::AppHandle, n: usize) -> Result<(), String> {
    if n > 0 {
        app.global_shortcut()
            .on_shortcut(PRESETS[n - 1], |app, _, evt| {
                if evt.state == ShortcutState::Pressed {
                    #[cfg(target_os = "macos")]
                    mac_menu::dispatch(app, "save-area");
                    #[cfg(not(target_os = "macos"))]
                    if let Some(w) = app.get_webview_window("main") {
                        let _ = w.emit("tray-action", "area");
                    }
                }
            })
            .map_err(|e| format!("No se pudo registrar el atajo; puede estar ya en uso. {e}"))?;
    }
    Ok(())
}
pub fn start(app: &tauri::AppHandle) -> Result<(), String> {
    if supported() {
        register(app, selected(app))
    } else {
        Ok(())
    }
}
pub fn choose(app: &tauri::AppHandle, id: &str) -> Option<Result<String, String>> {
    let n = id.strip_prefix("shortcut-")?.parse::<usize>().ok()?;
    if n > 2 || !supported() {
        return None;
    }
    Some((|| {
        let old = selected(app);
        if n != old {
            let path = config(app)?;
            fs::create_dir_all(path.parent().ok_or("Carpeta de configuración inválida")?)
                .map_err(|e| e.to_string())?;
            if old > 0 {
                let _ = app.global_shortcut().unregister(PRESETS[old - 1]);
            }
            if let Err(e) = register(app, n) {
                let _ = register(app, old);
                return Err(e);
            }
            if let Err(e) = fs::write(&path, n.to_string()) {
                if n > 0 {
                    let _ = app.global_shortcut().unregister(PRESETS[n - 1]);
                }
                let _ = register(app, old);
                return Err(e.to_string());
            }
        } else if n > 0 && !app.global_shortcut().is_registered(PRESETS[n - 1]) {
            register(app, n)?;
        }
        Ok(if n == 0 {
            "Atajo desactivado.".into()
        } else {
            format!("Atajo activo: {}.", LABELS[n - 1])
        })
    })())
}
