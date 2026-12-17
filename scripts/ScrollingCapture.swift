import AppKit
import CoreGraphics
import ScreenCaptureKit

@_cdecl("inexo_scroll_capture")
public func inexoScrollCapture() {
    DispatchQueue.main.async {
        guard #available(macOS 14.0, *) else {
            let alert = NSAlert()
            alert.messageText = "La captura con desplazamiento requiere macOS 14 o posterior."
            alert.runModal()
            return
        }
        ScrollCapture.shared.choose()
    }
}

private final class ScrollActivity: @unchecked Sendable {
    static let shared = ScrollActivity()
    private let lock = NSLock()
    private var running = false
    func set(_ next: Bool) { lock.lock(); defer { lock.unlock() }; running = next }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return running }
}

@_cdecl("inexo_scroll_busy")
public func inexoScrollBusy() -> Int32 { ScrollActivity.shared.get() ? 1 : 0 }

// Compare horizontal luminance patterns well away from fixed browser chrome.
enum ScrollOverlap {
    static func find(_ older: [UInt8], _ newer: [UInt8], width: Int,
                     height: Int) -> Int? {
        guard width >= 8, height >= 40, older.count == width * height,
              newer.count == width * height else { return nil }
        let edge = height / 12
        let minShift = max(3, height / 90)
        let maxShift = height * 2 / 3

        func score(_ shift: Int, stride: Int) -> (Double, Double) {
            var errors = 0, contrast = 0, count = 0
            for y in Swift.stride(from: edge, to: height - shift - edge, by: stride) {
                for x in 1..<(width - 1) {
                    let i = (y + shift) * width + x, j = y * width + x
                    let a = Int(older[i]), b = Int(newer[j])
                    let gradient = abs(a - Int(older[i - 1]))
                        + abs(a - Int(older[i - width]))
                        + abs(b - Int(newer[j - 1]))
                        + abs(b - Int(newer[j - width]))
                    if gradient > 16 {
                        errors += abs(a - b); contrast += gradient; count += 1
                    }
                }
            }
            guard count > 40, contrast > 0 else { return (.infinity, 0) }
            return (Double(errors) / Double(count), Double(count))
        }

        let zero = score(0, stride: 3).0
        guard zero.isFinite && zero > 1.8 else { return nil }
        var candidates: [(Int, Double)] = []
        for offset in minShift...maxShift {
            let error = score(offset, stride: 3).0
            if error.isFinite { candidates.append((offset, error)) }
        }
        candidates.sort { $0.1 < $1.1 }
        guard let best = candidates.first, best.1 <= 13, best.1 < zero * 0.6 else { return nil }
        if let runnerUp = candidates.first(where: { abs($0.0 - best.0) > 3 }),
           runnerUp.1 < max(best.1 * 1.35, best.1 + 1.6) { return nil }
        return best.0
    }

    static func sample(_ image: CGImage, width: Int = 40) -> [UInt8]? {
        // Preserve the vertical axis so the detected offset is in image pixels.
        var buf = [UInt8](repeating: 0, count: width * image.height)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let cg = CGContext(data: raw.baseAddress, width: width,
                height: image.height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            cg.interpolationQuality = .medium
            cg.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
            return true
        }
        return ok ? buf : nil
    }
}

@available(macOS 14.0, *)
@MainActor final class ScrollCapture: NSObject, NSWindowDelegate {
    static let shared = ScrollCapture()
    private var window: SCWindow?
    private var panel: NSPanel?
    private var label: NSTextField?
    private var addButton: NSButton?
    private var undoButton: NSButton?
    private var finishButton: NSButton?
    private var choosing = false
    private var busy = false
    private var generation = 0
    private var shots: [CGImage] = []
    private var shifts: [Int] = []
    private let maxShots = 12
    private let maxPixels = 16_000_000

    func choose() {
        if let panel { panel.orderFrontRegardless(); return }
        guard !choosing else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            alert("Autoriza iNexoTools en Grabación de pantalla antes de capturar.")
            return
        }
        choosing = true
        ScrollActivity.shared.set(true)
        Task {
            defer {
                choosing = false
                if panel == nil { ScrollActivity.shared.set(false) }
            }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                let own = ProcessInfo.processInfo.processIdentifier
                let windows = content.windows.filter {
                    $0.isOnScreen && $0.windowLayer == 0 && $0.frame.width >= 300
                        && $0.frame.height >= 240 && $0.owningApplication != nil
                        && $0.owningApplication?.processID != own
                }.prefix(50)
                guard !windows.isEmpty else { alert("No hay ventanas visibles para capturar."); return }
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
                for w in windows {
                    let title = w.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let visibleTitle = String(title.prefix(65))
                    let owner = w.owningApplication?.applicationName ?? "Aplicación"
                    picker.addItem(withTitle: "\(owner) · \(visibleTitle.isEmpty ? "Ventana" : visibleTitle) [\(w.windowID)]")
                }
                let dialog = NSAlert()
                dialog.messageText = "Captura con desplazamiento"
                dialog.informativeText = "Elige la ventana que quieres capturar. Empieza en la parte de arriba y desplázate hacia abajo, conservando al menos la mitad del contenido visible entre tomas."
                dialog.accessoryView = picker
                dialog.addButton(withTitle: "Elegir ventana")
                dialog.addButton(withTitle: "Cancelar")
                NSApp.activate(ignoringOtherApps: true)
                guard dialog.runModal() == .alertFirstButtonReturn,
                    let selected = windows.dropFirst(picker.indexOfSelectedItem).first else { return }
                window = selected
                installPanel()
            } catch { alert("No se pudieron consultar las ventanas de macOS.") }
        }
    }

    private func installPanel() {
        generation += 1
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 118),
                        styleMask: [.titled, .closable, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.delegate = self
        p.title = "iNexoTools · Captura con desplazamiento"
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let label = NSTextField(wrappingLabelWithString: "")
        label.maximumNumberOfLines = 2
        let add = NSButton(title: "Añadir tramo", target: self, action: #selector(addShot))
        let undo = NSButton(title: "Deshacer", target: self, action: #selector(undoShot))
        let finish = NSButton(title: "Copiar PNG", target: self, action: #selector(finish))
        let cancel = NSButton(title: "Cancelar", target: self, action: #selector(cancel))
        let buttons = NSStackView(views: [add, undo, finish, cancel])
        buttons.spacing = 7
        let content = NSStackView(views: [label, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let host = p.contentView else { return }
        host.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 14),
            content.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -14),
            content.topAnchor.constraint(equalTo: host.topAnchor, constant: 12),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 388)
        ])
        if let rect = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: rect.maxX - 435, y: rect.minY + 18))
        }
        self.label = label; addButton = add; undoButton = undo; finishButton = finish; panel = p
        refresh("Coloca la ventana al inicio y pulsa Añadir tramo.")
        p.orderFrontRegardless()
    }

    @objc private func addShot() {
        guard let selected = window, !busy, shots.count < maxShots else { return }
        busy = true
        refresh("Capturando la ventana seleccionada…")
        let current = generation
        Task {
            defer { if generation == current { busy = false; refresh() } }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let target = content.windows.first(where: { $0.windowID == selected.windowID &&
                    $0.owningApplication?.processID == selected.owningApplication?.processID && $0.isOnScreen }) else {
                    if generation == current { refresh("La ventana ya no está visible. Vuelve a abrirla o copia lo capturado.") }
                    return
                }
                let configuration = SCStreamConfiguration()
                let scale = min(1.0, 1440.0 / max(target.frame.width, target.frame.height))
                configuration.width = max(1, Int(target.frame.width * scale))
                configuration.height = max(1, Int(target.frame.height * scale))
                configuration.showsCursor = false
                configuration.ignoreShadowsSingleWindow = true
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                guard generation == current else { return }
                guard let previous = shots.last else {
                    shots.append(image)
                    refresh("Primer tramo listo. Desplázate hacia abajo manteniendo parte de la vista anterior.")
                    return
                }
                guard previous.width == image.width && previous.height == image.height else {
                    refresh("El tamaño de la ventana ha cambiado. Devuélvela al tamaño inicial o copia lo capturado.")
                    return
                }
                let shift = await Task.detached(priority: .userInitiated) { () -> Int? in
                    guard let a = ScrollOverlap.sample(previous), let b = ScrollOverlap.sample(image) else { return nil }
                    return ScrollOverlap.find(a, b, width: 40, height: image.height)
                }.value
                guard generation == current else { return }
                guard let shift else {
                    refresh("No encontré un solape claro. Desplázate menos y prueba otra vez.")
                    return
                }
                guard image.width * (image.height + shifts.reduce(shift, +)) <= maxPixels else {
                    refresh("Límite de imagen alcanzado. Copia esta parte y empieza otra.")
                    return
                }
                shots.append(image)
                shifts.append(shift)
                refresh("\(shots.count) tramos unidos. Añade otro o copia el PNG.")
            } catch {
                if generation == current { refresh("macOS no pudo capturar esa ventana.") }
            }
        }
    }

    @objc private func undoShot() {
        guard !busy, !shots.isEmpty else { return }
        shots.removeLast()
        if !shifts.isEmpty { shifts.removeLast() }
        refresh(shots.isEmpty ? "Añade un tramo para empezar de nuevo." : "Último tramo retirado. Añade otro o copia el PNG.")
    }

    @objc private func finish() {
        guard !busy, !shots.isEmpty else { return }
        busy = true
        refresh("Preparando PNG…")
        let frames = shots, offsets = shifts, active = generation
        Task {
            let png = await Task.detached(priority: .userInitiated) {
                Self.join(frames, shifts: offsets)
            }.value
            guard generation == active else { return }
            busy = false
            guard let png, png.withUnsafeBytes({ inexoCopyPNG($0.bindMemory(to: UInt8.self).baseAddress, png.count) }) == 1
            else { refresh("No se pudo copiar. Prueba con menos tramos."); return }
            cancel()
        }
    }

    nonisolated static func join(_ frames: [CGImage], shifts: [Int]) -> Data? {
        guard let first = frames.first else { return nil }
        let h = first.height + shifts.reduce(0,+)
        guard let ctx = CGContext(data: nil, width: first.width, height: h,
            bitsPerComponent: 8, bytesPerRow: first.width*4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        var offset = 0
        // New frames replace their overlapping lower area, so fixed bottom controls
        // appear only once. Starting below the first 12% suppresses fixed top chrome.
        for (i, frame) in frames.enumerated() {
            if i > 0 { offset += shifts[i - 1] }
            let top = i == 0 ? 0 : frame.height / 8
            guard let body = frame.cropping(to: CGRect(x: 0, y: top, width: frame.width,
                height: frame.height - top)) else { return nil }
            ctx.draw(body, in: CGRect(x: 0, y: h - offset - frame.height,
                width: frame.width, height: frame.height - top))
        }
        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private func refresh(_ text: String? = nil) {
        if let text { label?.stringValue = text }
        addButton?.isEnabled = !busy && shots.count < maxShots
        undoButton?.isEnabled = !busy && !shots.isEmpty
        finishButton?.isEnabled = !busy && !shots.isEmpty
    }

    @objc private func cancel() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        generation += 1
        ScrollActivity.shared.set(false)
        panel = nil; label = nil; addButton = nil; undoButton = nil; finishButton = nil
        window = nil; shots.removeAll(); shifts.removeAll(); busy = false
    }

    private func alert(_ text: String) {
        let dialog = NSAlert()
        dialog.messageText = "Captura con desplazamiento"
        dialog.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        dialog.runModal()
    }
}
