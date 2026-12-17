#[cfg(target_os = "macos")]
use std::{
    ffi::{c_char, c_int, c_void, CString},
    os::unix::ffi::OsStrExt,
    sync::OnceLock,
};

#[cfg(target_os = "macos")]
type InstallMenu =
    unsafe extern "C" fn(extern "C" fn(*const c_char), extern "C" fn() -> c_int, c_int) -> c_int;

struct PinBridge {
    choose: unsafe extern "C" fn(),
    clear: unsafe extern "C" fn(),
    note: unsafe extern "C" fn(),
    prefs: unsafe extern "C" fn(),
    allowed: unsafe extern "C" fn() -> c_int,
    login: unsafe extern "C" fn(c_int) -> c_int,
    check: unsafe extern "C" fn(),
    menu: Option<InstallMenu>,
    png: unsafe extern "C" fn(*const u8, usize) -> c_int,
    clipboard_check: unsafe extern "C" fn(),
    feedback: Option<unsafe extern "C" fn(c_int)>,
    toggle: Option<unsafe extern "C" fn()>,
    scroll: Option<unsafe extern "C" fn()>,
    window_record: Option<unsafe extern "C" fn()>,
    history: Option<unsafe extern "C" fn()>,
    scroll_busy: Option<unsafe extern "C" fn() -> c_int>,
    record_busy: Option<unsafe extern "C" fn() -> c_int>,
}

#[cfg(target_os = "macos")]
extern "C" {
    fn dlopen(name: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlclose(handle: *mut c_void) -> c_int;
}

#[cfg(target_os = "macos")]
fn bridge() -> Result<&'static PinBridge, &'static str> {
    static BRIDGE: OnceLock<Option<PinBridge>> = OnceLock::new();
    BRIDGE
        .get_or_init(|| {
            let file = std::env::current_exe()
                .ok()?
                .with_file_name("libInexoPin.dylib");
            let path = CString::new(file.as_os_str().as_bytes()).ok()?;
            // Bundle-only library. Keep the handle alive as long as AppKit/Swift can call back.
            unsafe {
                let handle = dlopen(path.as_ptr(), 2 | 4);
                if handle.is_null() {
                    return None;
                }
                let choose = dlsym(handle, c"inexo_pin_choose".as_ptr());
                let clear = dlsym(handle, c"inexo_pin_clear".as_ptr());
                let note = dlsym(handle, c"inexo_note_open".as_ptr());
                let prefs = dlsym(handle, c"inexo_capture_settings".as_ptr());
                let allowed = dlsym(handle, c"inexo_capture_allowed".as_ptr());
                let login = dlsym(handle, c"inexo_login_item".as_ptr());
                let check = dlsym(handle, c"inexo_capture_check".as_ptr());
                let menu = dlsym(handle, c"inexo_install_menu".as_ptr());
                let png = dlsym(handle, c"inexo_copy_png".as_ptr());
                let clipboard_check = dlsym(handle, c"inexo_clipboard_check".as_ptr());
                let feedback = dlsym(handle, c"inexo_feedback".as_ptr());
                let toggle = dlsym(handle, c"inexo_menu_toggle".as_ptr());
                if [
                    choose,
                    clear,
                    note,
                    prefs,
                    allowed,
                    login,
                    check,
                    png,
                    clipboard_check,
                ]
                .iter()
                .any(|p| p.is_null())
                {
                    dlclose(handle);
                    return None;
                }
                let action = |name: &std::ffi::CStr| {
                    let raw = dlsym(handle, name.as_ptr());
                    (!raw.is_null())
                        .then(|| std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(raw))
                };
                let flag = |name: &std::ffi::CStr| {
                    let raw = dlsym(handle, name.as_ptr());
                    (!raw.is_null()).then(|| {
                        std::mem::transmute::<*mut c_void, unsafe extern "C" fn() -> c_int>(raw)
                    })
                };
                Some(PinBridge {
                    scroll: action(c"inexo_scroll_capture"),
                    window_record: action(c"inexo_record_window"),
                    history: action(c"inexo_history_open"),
                    scroll_busy: flag(c"inexo_scroll_busy"),
                    record_busy: flag(c"inexo_record_window_busy"),
                    choose: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(choose),
                    clear: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(clear),
                    note: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(note),
                    prefs: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(prefs),
                    menu: (!menu.is_null())
                        .then(|| std::mem::transmute::<*mut c_void, InstallMenu>(menu)),
                    feedback: (!feedback.is_null()).then(|| {
                        std::mem::transmute::<*mut c_void, unsafe extern "C" fn(c_int)>(feedback)
                    }),
                    toggle: (!toggle.is_null()).then(|| {
                        std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(toggle)
                    }),
                    png: std::mem::transmute::<
                        *mut c_void,
                        unsafe extern "C" fn(*const u8, usize) -> c_int,
                    >(png),
                    clipboard_check: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(
                        clipboard_check,
                    ),
                    check: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(check),
                    login: std::mem::transmute::<*mut c_void, unsafe extern "C" fn(c_int) -> c_int>(
                        login,
                    ),
                    allowed: std::mem::transmute::<*mut c_void, unsafe extern "C" fn() -> c_int>(
                        allowed,
                    ),
                })
            }
        })
        .as_ref()
        .ok_or("El módulo de ventanas flotantes no está disponible en esta compilación.")
}

#[cfg(target_os = "macos")]
pub fn choose() -> Result<(), &'static str> {
    unsafe {
        (bridge()?.choose)();
    }
    Ok(())
}
#[cfg(target_os = "macos")]
pub fn clear() -> Result<(), &'static str> {
    unsafe {
        (bridge()?.clear)();
    }
    Ok(())
}

pub fn note() -> Result<(), &'static str> {
    unsafe {
        (bridge()?.note)();
    }
    Ok(())
}
pub fn prefs() -> Result<(), &'static str> {
    unsafe {
        (bridge()?.prefs)();
    }
    Ok(())
}
pub fn allowed() -> Result<bool, &'static str> {
    Ok(unsafe { (bridge()?.allowed)() } != 0)
}

pub fn login(request: c_int) -> Result<c_int, &'static str> {
    Ok(unsafe { (bridge()?.login)(request) })
}

pub fn verify_capture() -> Result<(), &'static str> {
    unsafe {
        (bridge()?.check)();
    }
    Ok(())
}

/// Sonido y animación: 0 al empezar a seleccionar, 1 al terminar la captura.
pub fn feedback(kind: c_int) {
    if let Some(f) = bridge().ok().and_then(|b| b.feedback) {
        unsafe { f(kind) }
    }
}

pub fn toggle_menu() {
    if let Some(f) = bridge().ok().and_then(|b| b.toggle) {
        unsafe { f() }
    }
}

pub fn native_tool(name: &str) -> Result<(), &'static str> {
    let b = bridge()?;
    let f = match name {
        "scroll-capture" => b.scroll,
        "record-window" => b.window_record,
        "capture-history" => b.history,
        _ => None,
    }
    .ok_or("La herramienta no está disponible en esta compilación.")?;
    unsafe { f() };
    Ok(())
}

pub fn native_capture_busy() -> bool {
    bridge().ok().is_some_and(|b| {
        [b.scroll_busy, b.record_busy]
            .into_iter()
            .flatten()
            .any(|f| unsafe { f() } != 0)
    })
}

static APP: OnceLock<tauri::AppHandle> = OnceLock::new();

pub fn install_menu(app: &tauri::AppHandle, preview: bool) -> bool {
    let Some(install) = bridge().ok().and_then(|b| b.menu) else {
        return false;
    };
    let _ = APP.set(app.clone());
    unsafe { install(menu_action, menu_state, i32::from(preview)) != 0 }
}

extern "C" fn menu_action(raw: *const c_char) {
    if raw.is_null() {
        return;
    }
    let Ok(id) = (unsafe { std::ffi::CStr::from_ptr(raw) }).to_str() else {
        return;
    };
    let Some(app) = APP.get() else {
        return;
    };
    if id == "quit" {
        if !crate::BUSY.load(std::sync::atomic::Ordering::Acquire)
            && !crate::modes::video_busy()
            && !native_capture_busy()
        {
            app.exit(0);
        } else {
            crate::mac_menu::alert(app, "Termina primero la captura o grabación en curso.");
        }
    } else {
        crate::mac_menu::dispatch(app, id);
    }
}

extern "C" fn menu_state() -> c_int {
    APP.get()
        .map(crate::mac_menu::panel_flags)
        .unwrap_or_default()
}

pub fn copy_png(data: &[u8]) -> Result<(), String> {
    crate::valid_png(data)?;
    let clipboard = bridge()?.png;
    if unsafe { clipboard(data.as_ptr(), data.len()) } == 1 {
        Ok(())
    } else {
        Err("No se pudo copiar la imagen al portapapeles.".into())
    }
}

pub fn verify_clipboard() -> Result<(), &'static str> {
    unsafe {
        (bridge()?.clipboard_check)();
    }
    Ok(())
}
