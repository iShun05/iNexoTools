import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import ScreenCaptureKit
import OSLog

@_cdecl("inexo_pin_choose")
public func inexoPinChoose() {
    DispatchQueue.main.async {
        guard #available(macOS 13.0, *) else { return }
        PinController.shared.choose()
    }
}

@_cdecl("inexo_pin_clear")
public func inexoPinClear() {
    DispatchQueue.main.async {
        guard #available(macOS 13.0, *) else { return }
        PinController.shared.clear()
    }
}

@available(macOS 13.0, *)
@MainActor private final class PinController: NSObject, NSWindowDelegate {
    static let shared = PinController()
    private var stream: SCStream?
    private var frames: PinFrames?
    private var panel: NSPanel?
    private var generation = 0
    private var choosing = false

    func choose() {
        guard !choosing else { return }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            message("Permiso de captura necesario", "Activa iNexoTools en Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla. Vuelve a abrir la app si macOS te lo pide.")
            return
        }
        choosing = true
        let requestGeneration = generation
        Task {
            defer { choosing = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard generation == requestGeneration else { return }
                let ownPID = ProcessInfo.processInfo.processIdentifier
                let choices = content.windows.filter { w in
                    w.windowLayer == 0 && w.isOnScreen &&
                    w.frame.width >= 80 && w.frame.height >= 60 &&
                    w.owningApplication != nil &&
                    w.owningApplication?.processID != ownPID
                }
                guard !choices.isEmpty else {
                    message("No hay ventanas para fijar", "Abre la ventana que quieras mantener a la vista e inténtalo de nuevo.")
                    return
                }
                let alert = NSAlert()
                alert.messageText = "Fijar ventana encima"
                alert.informativeText = "Elige la ventana que quieres seguir viendo aunque trabajes en otra. La copia es local y no se guarda."
                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 410, height: 28))
                for (i,w) in choices.enumerated() {
                    let owner = w.owningApplication?.applicationName ?? "App"
                    let title = w.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let label = title.isEmpty ? owner : owner + " · " + title
                    popup.addItem(withTitle: "\(i+1). \(String(label.prefix(76)))")
                }
                alert.accessoryView = popup
                alert.addButton(withTitle: "Fijar")
                alert.addButton(withTitle: "Cancelar")
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertFirstButtonReturn,
                    generation == requestGeneration,
                    choices.indices.contains(popup.indexOfSelectedItem)
                else { return }
                try await start(choices[popup.indexOfSelectedItem])
            } catch {
                message("No se pudo fijar la ventana", error.localizedDescription)
            }
        }
    }

    private func start(_ window: SCWindow) async throws {
        clear()
        let current = generation
        let config = SCStreamConfiguration()
        let sourceW = max(window.frame.width, 1)
        let sourceH = max(window.frame.height, 1)
        let scale = min(1.4, min(1440/sourceW, 900/sourceH))
        config.width = max(2, Int(sourceW * scale) & ~1)
        config.height = max(2, Int(sourceH * scale) & ~1)
        config.capturesAudio = false
        config.showsCursor = false
        config.queueDepth = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let floating = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: max(150, min(500, 420*sourceH/sourceW))),
                               styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        floating.level = .floating
        floating.isFloatingPanel = true
        floating.hidesOnDeactivate = false
        floating.isReleasedWhenClosed = false
        floating.title = window.owningApplication?.applicationName ?? "Ventana fijada"
        floating.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        floating.contentMinSize = NSSize(width: 180, height: 100)
        floating.delegate = self
        let image = NSImageView()
        image.imageScaling = .scaleProportionallyUpOrDown
        floating.contentView = image
        floating.center()
        let renderer = PinFrames()
        renderer.onImage = { [weak image] frame in image?.image = frame }
        renderer.onEnd = { [weak self] in
            guard let self, self.generation == current else { return }
            self.clear()
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let candidate = SCStream(filter: filter, configuration: config, delegate: renderer)
        try candidate.addStreamOutput(renderer, type: .screen, sampleHandlerQueue: renderer.queue)
        stream = candidate
        frames = renderer
        panel = floating
        do {
            try await candidate.startCapture()
            if generation == current { floating.orderFrontRegardless() }
            else { try? await candidate.stopCapture() }
        } catch {
            if generation == current {
                clear()
                throw error
            }
        }
    }

    func clear() {
        generation += 1
        let oldPanel = panel
        panel = nil
        oldPanel?.delegate = nil
        oldPanel?.close()
        if let old = stream {
            let renderer = frames
            Task {
                try? await old.stopCapture()
                if let renderer { try? old.removeStreamOutput(renderer, type: .screen) }
            }
        }
        stream = nil
        frames = nil
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === panel { clear() }
    }

    private func message(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

@available(macOS 13.0, *)
private final class PinFrames: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "dev.inexo.pin.frames", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let uiSlot = DispatchSemaphore(value: 1)
    var onImage: (@MainActor (NSImage) -> Void)?
    var onEnd: (@MainActor () -> Void)?

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sample),
              let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = entries.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue,
              let buffer = sample.imageBuffer,
              uiSlot.wait(timeout: .now()) == .success
        else { return }
        let input = CIImage(cvPixelBuffer: buffer)
        guard let frame = context.createCGImage(input, from: input.extent) else {
            uiSlot.signal()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.uiSlot.signal() }
            let image = NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
            self.onImage?(image)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        DispatchQueue.main.async { [weak self] in self?.onEnd?() }
    }
}

@_cdecl("inexo_capture_allowed")
public func inexoCaptureAllowed() -> Int32 {
    let allowed = CGPreflightScreenCaptureAccess()
    Logger(subsystem: "dev.inexo.screenshot", category: "Permission")
        .notice("ScreenCapture status: \(allowed ? "granted" : "missing", privacy: .public)")
    return allowed ? 1 : 0
}

@_cdecl("inexo_capture_settings")
public func inexoCaptureSettings() {
    DispatchQueue.main.async {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(page)
        }
    }
}
