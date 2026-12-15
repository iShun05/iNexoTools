#![cfg_attr(
    all(target_os = "windows", not(debug_assertions)),
    windows_subsystem = "windows"
)]

use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
    sync::atomic::{AtomicBool, Ordering},
};
use tauri::{
    ipc::Response,
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    Emitter, Manager, WindowEvent,
};
use tauri_plugin_dialog::DialogExt;

const MAX_BYTES: usize = 64 * 1024 * 1024;
static BUSY: AtomicBool = AtomicBool::new(false);
struct Work;
impl Drop for Work {
    fn drop(&mut self) {
        BUSY.store(false, Ordering::Release);
    }
}

fn run(mut cmd: Command) -> Result<bool, String> {
    cmd.output()
        .map(|o| o.status.success())
        .map_err(|e| format!("No se pudo abrir la captura del sistema: {e}"))
}

#[cfg(target_os = "macos")]
fn capture_system(p: &Path) -> Result<bool, String> {
    let mut c = Command::new("/usr/sbin/screencapture");
    c.args(["-i", "-x", "-t", "png"]).arg(p);
    run(c)
}

#[cfg(target_os = "linux")]
fn capture_system(p: &Path) -> Result<bool, String> {
    let has = |s: &str| {
        std::env::var_os("PATH")
            .is_some_and(|v| std::env::split_paths(&v).any(|p| p.join(s).is_file()))
    };
    let wayland = std::env::var_os("WAYLAND_DISPLAY").is_some();
    let desktop = std::env::var("XDG_CURRENT_DESKTOP")
        .unwrap_or_default()
        .to_lowercase();
    if wayland
        && (desktop.contains("hyprland")
            || desktop.contains("sway")
            || (!desktop.contains("gnome") && !desktop.contains("kde")))
        && has("grim")
        && has("slurp")
    {
        let o = Command::new("slurp").output().map_err(|e| e.to_string())?;
        if !o.status.success() {
            return Ok(false);
        }
        let g = String::from_utf8_lossy(&o.stdout);
        let mut c = Command::new("grim");
        c.args(["-g", g.trim()]).arg(p);
        return run(c);
    }
    if desktop.contains("kde") && has("spectacle") {
        let mut c = Command::new("spectacle");
        c.args(["-b", "-r", "-n", "-o"]).arg(p);
        return run(c);
    }
    if has("gnome-screenshot") {
        let mut c = Command::new("gnome-screenshot");
        c.args(["-a", "-f"]).arg(p);
        return run(c);
    }
    if has("xfce4-screenshooter") {
        let mut c = Command::new("xfce4-screenshooter");
        c.args(["-r", "-s"]).arg(p);
        return run(c);
    }
    Err("No se encontró un capturador del escritorio. En Hyprland instala grim y slurp; también puedes importar una captura del sistema.".into())
}

#[cfg(target_os = "windows")]
fn capture_system(p: &Path) -> Result<bool, String> {
    use std::os::windows::process::CommandExt;
    let ps = PathBuf::from(std::env::var_os("SystemRoot").ok_or("Windows no indicó SystemRoot.")?)
        .join(r"System32\WindowsPowerShell\v1.0\powershell.exe");
    let script = r#"
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
$r = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$b = New-Object Drawing.Bitmap $r.Width,$r.Height
$g = [Drawing.Graphics]::FromImage($b)
try {
  $g.CopyFromScreen($r.Location,[Drawing.Point]::Empty,$r.Size)
  $b.Save($env:INEXO_CAPTURE_DEST,[Drawing.Imaging.ImageFormat]::Png)
} finally { $g.Dispose(); $b.Dispose() }
"#;
    let mut c = Command::new(ps);
    c.creation_flags(0x08000000)
        .args(["-NoProfile", "-NonInteractive", "-Command", script])
        .env("INEXO_CAPTURE_DEST", p);
    run(c)
}

fn capture_folder() -> Result<PathBuf, String> {
    #[cfg(target_os = "windows")]
    let home = std::env::var_os("USERPROFILE");
    #[cfg(not(target_os = "windows"))]
    let home = std::env::var_os("HOME");
    let p = PathBuf::from(home.ok_or("No se encontró la carpeta de usuario.")?)
        .join("Downloads")
        .join("IA-Temporal");
    fs::create_dir_all(&p).map_err(|e| format!("No se pudo preparar Descargas: {e}"))?;
    Ok(p)
}

#[tauri::command]
async fn capture(window: tauri::WebviewWindow) -> Result<Response, String> {
    if BUSY.swap(true, Ordering::AcqRel) {
        return Err("Ya hay una captura abierta.".into());
    }
    let _work = Work;
    window.hide().map_err(|e| e.to_string())?;
    let result = tauri::async_runtime::spawn_blocking(|| {
        std::thread::sleep(std::time::Duration::from_millis(350));
        let folder = tempfile::Builder::new().prefix("iNexoScreenshot-").tempdir_in(capture_folder()?)
            .map_err(|e| e.to_string())?;
        let file = folder.path().join("capture.png");
        let done = capture_system(&file)?;
        if !done || !file.is_file() {
            #[cfg(target_os = "macos")]
            return Err("Captura cancelada o bloqueada. Si es la primera vez, revisa el permiso de Grabación de pantalla.".into());
            #[cfg(not(target_os = "macos"))]
            return Err("Captura cancelada o no disponible en este escritorio.".into());
        }
        let meta = fs::metadata(&file).map_err(|e| e.to_string())?;
        if meta.len() > MAX_BYTES as u64 { return Err("La captura supera 64 MB.".into()); }
        let data = fs::read(file).map_err(|e| e.to_string())?;
        if !data.starts_with(b"\x89PNG\r\n\x1a\n") { return Err("El capturador no devolvió un PNG.".into()); }
        Ok(Response::new(data))
    }).await;
    show(&window);
    result.map_err(|e| e.to_string())?
}

fn valid_png(data: &[u8]) -> Result<(), String> {
    if data.len() < 24
        || data.len() > MAX_BYTES
        || !data.starts_with(b"\x89PNG\r\n\x1a\n")
        || &data[12..16] != b"IHDR"
    {
        return Err("PNG inválido o mayor de 64 MB.".into());
    }
    let w = u32::from_be_bytes(data[16..20].try_into().unwrap());
    let h = u32::from_be_bytes(data[20..24].try_into().unwrap());
    if w == 0 || h == 0 || u64::from(w) * u64::from(h) > 40_000_000 {
        return Err("Dimensiones de PNG no admitidas (máx. 40 megapíxeles).".into());
    }
    Ok(())
}

#[tauri::command]
async fn save_png(app: tauri::AppHandle, data: Vec<u8>) -> Result<bool, String> {
    valid_png(&data)?;
    let selection = tauri::async_runtime::spawn_blocking(move || {
        app.dialog()
            .file()
            .add_filter("Imagen PNG", &["png"])
            .set_file_name("captura.png")
            .blocking_save_file()
    })
    .await
    .map_err(|e| e.to_string())?;
    let Some(file) = selection else {
        return Ok(false);
    };
    let path = file.into_path().map_err(|e| e.to_string())?;
    let mut f = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&path)
        .map_err(|e| format!("No se guardó; usa un nombre de archivo que no exista. {e}"))?;
    use std::io::Write;
    if let Err(e) = f.write_all(&data) {
        drop(f);
        let _ = fs::remove_file(path);
        return Err(e.to_string());
    }
    Ok(true)
}

#[tauri::command]
fn copy_png(
    data: Vec<u8>,
    clipboard: tauri::State<'_, std::sync::Mutex<Option<arboard::Clipboard>>>,
) -> Result<(), String> {
    valid_png(&data)?;
    let image = image::load_from_memory_with_format(&data, image::ImageFormat::Png)
        .map_err(|e| e.to_string())?
        .into_rgba8();
    let (width, height) = image.dimensions();
    let mut slot = clipboard
        .lock()
        .map_err(|_| "Portapapeles no disponible.")?;
    if slot.is_none() {
        *slot = Some(arboard::Clipboard::new().map_err(|e| e.to_string())?);
    }
    slot.as_mut()
        .unwrap()
        .set_image(arboard::ImageData {
            width: width as usize,
            height: height as usize,
            bytes: std::borrow::Cow::Owned(image.into_raw()),
        })
        .map_err(|e| e.to_string())
}

fn show(w: &tauri::WebviewWindow) {
    let _ = w.show();
    let _ = w.unminimize();
    let _ = w.set_focus();
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(std::sync::Mutex::new(None::<arboard::Clipboard>))
        .invoke_handler(tauri::generate_handler![capture, save_png, copy_png])
        .on_window_event(|w, e| {
            if let WindowEvent::CloseRequested { api, .. } = e {
                api.prevent_close();
                let _ = w.hide();
            }
        })
        .setup(|app| {
            #[cfg(target_os = "macos")]
            app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            let take = MenuItem::with_id(app, "take", "Nueva captura", true, None::<&str>)?;
            let edit = MenuItem::with_id(app, "edit", "Abrir editor", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Salir", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&take, &edit, &quit])?;
            let tray = TrayIconBuilder::new()
                .tooltip("iNexoScreenshot")
                .menu(&menu);
            #[cfg(target_os = "macos")]
            let tray_image = tauri::image::Image::from_bytes(include_bytes!("../icons/tray.png"))?;
            #[cfg(target_os = "macos")]
            let tray = tray.icon_templated(tray_image);
            #[cfg(not(target_os = "macos"))]
            let tray = tray.icon(tauri::image::Image::from_bytes(include_bytes!(
                "../icons/app.png"
            ))?);
            tray.on_menu_event(|app, event| match event.id().as_ref() {
                "quit" => app.exit(0),
                "edit" => {
                    if let Some(w) = app.get_webview_window("main") {
                        show(&w);
                    }
                }
                "take" => {
                    if let Some(w) = app.get_webview_window("main") {
                        show(&w);
                        let _ = w.emit("tray-capture", ());
                    }
                }
                _ => {}
            })
            .build(app)?;
            if std::env::args().any(|a| a == "--editor")
                || cfg!(target_os = "linux") && std::env::var_os("WAYLAND_DISPLAY").is_none()
            {
                if let Some(w) = app.get_webview_window("main") {
                    show(&w);
                }
            }
            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("No se pudo iniciar iNexoScreenshot");
}

#[cfg(test)]
mod tests {
    use super::*;
    fn header(w: u32, h: u32) -> Vec<u8> {
        let mut b = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR".to_vec();
        b.extend(w.to_be_bytes());
        b.extend(h.to_be_bytes());
        b
    }
    #[test]
    fn rejects_non_png_and_empty() {
        assert!(valid_png(b"hello").is_err());
        assert!(valid_png(&header(0, 40)).is_err());
    }
    #[test]
    fn limits_pixels_and_allows_4k() {
        assert!(valid_png(&header(u32::MAX, u32::MAX)).is_err());
        assert!(valid_png(&header(3840, 2160)).is_ok());
    }
}
