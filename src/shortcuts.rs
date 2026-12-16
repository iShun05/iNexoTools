use super::*;
use tauri_plugin_global_shortcut::{GlobalShortcutExt, ShortcutState};

// Cada opción registra uno o varios atajos con la acción del menú que lanzan.
#[cfg(target_os = "macos")]
const PRESETS: &[&[(&str, &str)]] = &[
    &[("Super+Alt+Shift+4", "save-area")],
    &[("Ctrl+Alt+Shift+4", "save-area")],
    &[
        ("Super+Shift+3", "save-full"),
        ("Super+Shift+4", "save-area"),
        ("Super+Shift+5", "panel"),
    ],
];
#[cfg(not(target_os = "macos"))]
const PRESETS: &[&[(&str, &str)]] = &[
    &[("Ctrl+Alt+Shift+4", "area")],
    &[("Ctrl+Alt+Shift+F8", "area")],
];
#[cfg(target_os = "macos")]
const LABELS: &[&str] = &["⌘ ⌥ ⇧ 4", "⌃ ⌥ ⇧ 4", "⌘ ⇧ 3, 4 y 5 (en lugar de macOS)"];
#[cfg(not(target_os = "macos"))]
const LABELS: &[&str] = &["Ctrl + Alt + Mayús + 4", "Ctrl + Alt + Mayús + F8"];
#[cfg(target_os = "macos")]
const SYSTEM_NOTE: &str = "\n\nSi macOS sigue abriendo su captura, desactiva ⌘⇧3, ⌘⇧4 y ⌘⇧5 en Ajustes del Sistema → Teclado → Atajos de teclado… → Capturas de pantalla.";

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
        .filter(|n| *n <= PRESETS.len())
        .unwrap_or(0)
}
pub fn menu(app: &tauri::App) -> tauri::Result<Submenu<tauri::Wry>> {
    let mut items = Vec::new();
    for (i, label) in LABELS.iter().enumerate() {
        let label = match (supported(), i) {
            (true, _) => label,
            (false, 0) => "No disponible en Wayland",
            (false, _) => "Configúralo en el compositor",
        };
        let id = format!("shortcut-{}", i + 1);
        items.push(MenuItem::with_id(
            app,
            id,
            label,
            supported(),
            None::<&str>,
        )?);
    }
    items.push(MenuItem::with_id(
        app,
        "shortcut-0",
        "Desactivar",
        supported(),
        None::<&str>,
    )?);
    let refs: Vec<&dyn tauri::menu::IsMenuItem<tauri::Wry>> = items
        .iter()
        .map(|i| i as &dyn tauri::menu::IsMenuItem<tauri::Wry>)
        .collect();
    Submenu::with_items(app, "Atajos de captura", true, &refs)
}
fn unregister(app: &tauri::AppHandle, n: usize) {
    if n > 0 {
        for (keys, _) in PRESETS[n - 1] {
            let _ = app.global_shortcut().unregister(*keys);
        }
    }
}
fn register(app: &tauri::AppHandle, n: usize) -> Result<(), String> {
    if n == 0 {
        return Ok(());
    }
    for (keys, action) in PRESETS[n - 1] {
        let action = *action;
        let done = app
            .global_shortcut()
            .on_shortcut(*keys, move |app, _, evt| {
                if evt.state == ShortcutState::Pressed {
                    #[cfg(target_os = "macos")]
                    if action == "panel" {
                        pin::toggle_menu();
                    } else {
                        mac_menu::dispatch(app, action);
                    }
                    #[cfg(not(target_os = "macos"))]
                    if let Some(w) = app.get_webview_window("main") {
                        let _ = w.emit("tray-action", action);
                    }
                }
            });
        if let Err(e) = done {
            unregister(app, n);
            return Err(format!(
                "No se pudo registrar el atajo; puede estar ya en uso. {e}"
            ));
        }
    }
    Ok(())
}
fn registered(app: &tauri::AppHandle, n: usize) -> bool {
    PRESETS[n - 1]
        .iter()
        .all(|(keys, _)| app.global_shortcut().is_registered(*keys))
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
    if n > PRESETS.len() || !supported() {
        return None;
    }
    Some((|| {
        let old = selected(app);
        if n != old {
            let path = config(app)?;
            fs::create_dir_all(path.parent().ok_or("Carpeta de configuración inválida")?)
                .map_err(|e| e.to_string())?;
            unregister(app, old);
            if let Err(e) = register(app, n) {
                let _ = register(app, old);
                return Err(e);
            }
            if let Err(e) = fs::write(&path, n.to_string()) {
                unregister(app, n);
                let _ = register(app, old);
                return Err(e.to_string());
            }
        } else if n > 0 && !registered(app, n) {
            unregister(app, n);
            register(app, n)?;
        }
        Ok(if n == 0 {
            "Atajo desactivado.".into()
        } else {
            #[cfg(target_os = "macos")]
            if n == 3 {
                return Ok(format!("Atajos activos: {}.{SYSTEM_NOTE}", LABELS[2]));
            }
            format!("Atajo activo: {}.", LABELS[n - 1])
        })
    })())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn presets_parse_and_match_labels() {
        assert_eq!(PRESETS.len(), LABELS.len());
        for set in PRESETS {
            for (keys, _) in *set {
                keys.parse::<tauri_plugin_global_shortcut::Shortcut>()
                    .unwrap();
            }
        }
    }
}
