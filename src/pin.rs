#[cfg(target_os = "macos")]
use std::{
    ffi::{c_char, c_int, c_void, CString},
    os::unix::ffi::OsStrExt,
    sync::OnceLock,
};

#[cfg(target_os = "macos")]
struct PinBridge {
    choose: unsafe extern "C" fn(),
    clear: unsafe extern "C" fn(),
    note: unsafe extern "C" fn(),
    prefs: unsafe extern "C" fn(),
    allowed: unsafe extern "C" fn() -> c_int,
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
                if [choose, clear, note, prefs, allowed]
                    .iter()
                    .any(|p| p.is_null())
                {
                    dlclose(handle);
                    return None;
                }
                Some(PinBridge {
                    choose: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(choose),
                    clear: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(clear),
                    note: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(note),
                    prefs: std::mem::transmute::<*mut c_void, unsafe extern "C" fn()>(prefs),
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
