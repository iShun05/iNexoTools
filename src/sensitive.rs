#[tauri::command]
pub async fn detect_sensitive(data: Vec<u8>) -> Result<String, String> {
    super::valid_png(&data)?;
    #[cfg(target_os = "macos")]
    return tauri::async_runtime::spawn_blocking(move || {
        let folder = tempfile::Builder::new()
            .prefix("iNexoSensitive-")
            .tempdir_in(super::capture_folder()?)
            .map_err(|_| "No se pudo preparar el OCR local.")?;
        let path = folder.path().join("capture.png");
        std::fs::write(&path, data).map_err(|_| "No se pudo preparar la imagen para el OCR.")?;
        let exe = std::env::current_exe().map_err(|_| "No se encontró el OCR local.")?;
        let result = std::process::Command::new(exe.with_file_name("inexo-sensitive"))
            .arg(path)
            .output()
            .map_err(|_| "El detector local no está instalado.")?;
        if !result.status.success() || result.stdout.len() > 64 * 1024 {
            return Err("No se pudo analizar la captura.".into());
        }
        String::from_utf8(result.stdout)
            .map_err(|_| "El detector devolvió un resultado inválido.".into())
    })
    .await
    .map_err(|_| "No se pudo iniciar el análisis local.")?;
    #[cfg(not(target_os = "macos"))]
    Err("La detección automática de datos sensibles aún no está disponible en este sistema.".into())
}
