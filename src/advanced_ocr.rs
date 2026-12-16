#[tauri::command]
pub async fn advanced_ocr(data: Vec<u8>, format: String) -> Result<String, String> {
    if !matches!(format.as_str(), "csv" | "qr") {
        return Err("Formato de OCR no admitido.".into());
    }
    super::valid_png(&data)?;
    #[cfg(target_os = "macos")]
    return tauri::async_runtime::spawn_blocking(move || {
        let working = tempfile::Builder::new()
            .prefix("iNexoAdvancedOCR-")
            .tempdir_in(super::capture_folder()?)
            .map_err(|_| "No se pudo preparar el OCR local.")?;
        let path = working.path().join("capture.png");
        std::fs::write(&path, data).map_err(|_| "No se pudo preparar la imagen.")?;
        let helper = std::env::current_exe()
            .map_err(|_| "No se encontró el OCR local.")?
            .with_file_name("inexo-advanced-ocr");
        let output = std::process::Command::new(helper)
            .arg(format)
            .arg(path)
            .output()
            .map_err(|_| "El OCR avanzado no está instalado.")?;
        if !output.status.success() {
            if output.stderr.len() <= 512 {
                if let Ok(error) = std::str::from_utf8(&output.stderr) {
                    let line = error.trim();
                    if !line.is_empty() && !line.contains('\n') {
                        return Err(line.into());
                    }
                }
            }
            return Err("No se pudo leer la tabla o el QR.".into());
        }
        if output.stdout.len() > 262_144 {
            return Err("El resultado es demasiado grande.".into());
        }
        String::from_utf8(output.stdout).map_err(|_| "El OCR devolvió texto inválido.".into())
    })
    .await
    .map_err(|_| "No se pudo iniciar el OCR.")?;
    #[cfg(not(target_os = "macos"))]
    Err("El OCR avanzado aún no está disponible en este sistema.".into())
}
