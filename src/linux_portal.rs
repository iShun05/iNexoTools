use crate::{valid_png, Mode, MAX_BYTES};
use gio::glib::{self, variant::ToVariant, Variant, VariantDict};
use gio::{BusType, Cancellable, DBusCallFlags, DBusSignalFlags};
use std::cell::RefCell;
use std::fs;
use std::io::Read;
use std::path::Path;
use std::time::{Duration, Instant};

const BUS: &str = "org.freedesktop.portal.Desktop";
const DESKTOP: &str = "/org/freedesktop/portal/desktop";
const SCREENSHOT: &str = "org.freedesktop.portal.Screenshot";
const REQUEST: &str = "org.freedesktop.portal.Request";

/// Called from a blocking worker, only after an explicit menu action.
pub(crate) fn capture(destination: &Path, mode: Mode) -> Result<bool, String> {
    let context = glib::MainContext::new();
    let uri = context
        .with_thread_default(|| request_screenshot(&context, mode))
        .map_err(|_| "No se pudo preparar el portal de captura.".to_owned())??;
    let Some(uri) = uri else { return Ok(false) };
    copy_result(&uri, destination)?;
    Ok(true)
}

fn request_screenshot(context: &glib::MainContext, mode: Mode) -> Result<Option<String>, String> {
    let bus = gio::bus_get_sync(BusType::Session, Cancellable::NONE)
        .map_err(|_| "No se encontró el bus de sesión para el portal de captura.")?;
    let unique = bus
        .unique_name()
        .ok_or("El portal no indicó un identificador de sesión.")?;
    let token = format!("inexo_{}", glib::uuid_string_random().replace('-', "_"));
    let expected = format!(
        "{DESKTOP}/request/{}/{token}",
        unique.trim_start_matches(':').replace('.', "_")
    );

    let options = VariantDict::new(None);
    options.insert("handle_token", &token);
    // Always use the user-facing selector; never fall back to a silent full-screen capture.
    options.insert("interactive", true);
    let target: u32 = match mode {
        Mode::Area | Mode::Ocr => 4,
        Mode::Window => 2,
        _ => 1,
    };
    if let Ok(value) = bus.call_sync(
        Some(BUS),
        DESKTOP,
        "org.freedesktop.DBus.Properties",
        "Get",
        Some(&(SCREENSHOT, "AvailableTargets").to_variant()),
        None,
        DBusCallFlags::NONE,
        2_500,
        Cancellable::NONE,
    ) {
        if value
            .get::<(Variant,)>()
            .and_then(|(v,)| v.get::<u32>())
            .is_some_and(|mask| mask & target != 0)
        {
            options.insert("target", target);
        }
    }

    // Subscribe before calling Screenshot. The returned Request handle must match our unique token.
    let response = std::rc::Rc::new(RefCell::new(None));
    let out = response.clone();
    let _subscription = bus.subscribe_to_signal(
        Some(BUS),
        Some(REQUEST),
        Some("Response"),
        Some(&expected),
        None,
        DBusSignalFlags::NONE,
        move |signal| *out.borrow_mut() = Some(signal.parameters.clone()),
    );
    let params = Variant::tuple_from_iter(["".to_variant(), options.end()]);
    let close = |handle: &str| {
        let _ = bus.call_sync(
            Some(BUS),
            handle,
            REQUEST,
            "Close",
            None,
            None,
            DBusCallFlags::NONE,
            1_000,
            Cancellable::NONE,
        );
    };
    let reply = bus
        .call_sync(
            Some(BUS),
            DESKTOP,
            SCREENSHOT,
            "Screenshot",
            Some(&params),
            None,
            DBusCallFlags::NONE,
            7_000,
            Cancellable::NONE,
        )
        .map_err(|_| {
            close(&expected);
            "No se pudo abrir el portal de captura; comprueba el portal de tu escritorio."
        })?;
    if reply.type_().as_str() != "(o)" || reply.child_value(0).str() != Some(&expected) {
        close(&expected);
        return Err("El portal de captura devolvió una solicitud incompatible.".into());
    }
    let deadline = Instant::now() + Duration::from_secs(90);
    while Instant::now() < deadline {
        context.iteration(false);
        if let Some(value) = response.borrow_mut().take() {
            if value.type_().as_str() != "(ua{sv})" {
                return Err("Respuesta inesperada del portal de captura.".into());
            }
            return match value.child_get::<u32>(0) {
                0 => VariantDict::new(Some(&value.child_value(1)))
                    .lookup::<String>("uri")
                    .ok()
                    .flatten()
                    .map(Some)
                    .ok_or_else(|| "El portal no devolvió la imagen.".into()),
                1 => Ok(None),
                _ => Err("El portal no pudo completar la captura.".into()),
            };
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    close(&expected);
    Err("El selector de capturas agotó el tiempo de espera.".into())
}

fn local_path(uri: &str) -> Result<std::path::PathBuf, String> {
    // Only the trusted portal response is accepted, and only local file URIs.
    let (path, host) =
        glib::filename_from_uri(uri).map_err(|_| "El portal devolvió una ubicación no válida.")?;
    if host.as_deref().is_some_and(|h| h != "localhost") || !path.is_absolute() {
        return Err("El portal no devolvió un archivo local.".into());
    }
    Ok(path)
}

fn copy_result(uri: &str, destination: &Path) -> Result<(), String> {
    let path = local_path(uri)?;
    let metadata = fs::symlink_metadata(&path).map_err(|_| "La captura no está disponible.")?;
    if !metadata.file_type().is_file() || metadata.len() > MAX_BYTES as u64 {
        return Err("La captura no es un archivo PNG de tamaño admitido.".into());
    }
    let mut bytes = Vec::new();
    fs::File::open(path)
        .and_then(|f| f.take(MAX_BYTES as u64 + 1).read_to_end(&mut bytes))
        .map_err(|_| "No se pudo leer la captura del portal.")?;
    valid_png(&bytes)?;
    fs::write(destination, bytes).map_err(|_| "No se pudo guardar la captura temporal.".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_accepts_local_file_uris() {
        assert_eq!(
            local_path("file:///tmp/una%20captura.png").unwrap(),
            Path::new("/tmp/una captura.png")
        );
        assert!(local_path("file://remote.invalid/tmp/capture.png").is_err());
        assert!(local_path("https://remote.invalid/capture.png").is_err());
    }
}
