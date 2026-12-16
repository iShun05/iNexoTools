import AppKit
import AVFoundation
import ScreenCaptureKit

private final class RecordingBusy: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    func value() -> Bool { lock.lock(); defer { lock.unlock() }; return active }
    func set(_ value: Bool) { lock.lock(); defer { lock.unlock() }; active = value }
}
private let windowRecordingBusy = RecordingBusy()

@_cdecl("inexo_record_window_busy")
public func inexoRecordWindowBusy() -> Int32 { windowRecordingBusy.value() ? 1 : 0 }

@_cdecl("inexo_record_window")
public func inexoRecordWindow() {
    DispatchQueue.main.async {
        guard #available(macOS 15, *) else {
            let alert = NSAlert()
            alert.messageText = "Grabar una ventana requiere macOS 15 o posterior."
            alert.runModal()
            return
        }
        WindowRecorder.shared.choose()
    }
}

@available(macOS 15, *)
@MainActor private final class WindowRecorder: NSObject, NSWindowDelegate, SCStreamDelegate, SCRecordingOutputDelegate {
    static let shared = WindowRecorder()
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var panel: NSPanel?
    private var staging: URL?
    private var temporaryMovie: URL?
    private var timeout: Timer?
    private var finalization: Timer?
    private var pending = false { didSet { windowRecordingBusy.set(pending) } }
    private var stopping = false
    private var keep = false
    private var started = false

    func choose() {
        guard !pending else { panel?.orderFrontRegardless(); return }
        pending = true
        Task {
            do {
                guard CGPreflightScreenCaptureAccess() else {
                    throw Failure("Activa iNexoTools en Grabación de pantalla antes de grabar.")
                }
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                let windows = content.windows.filter {
                    $0.windowLayer == 0 && $0.isOnScreen && $0.frame.width > 120 && $0.frame.height > 100 &&
                    $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier &&
                    !($0.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                }
                guard !windows.isEmpty else { throw Failure("No hay ventanas visibles para grabar.") }
                let picker = NSPopUpButton(frame: NSRect(x: 0, y: 29, width: 340, height: 26), pullsDown: false)
                for (idx, window) in windows.enumerated() {
                    let title = String((window.title ?? "").prefix(48))
                    picker.addItem(withTitle: "\(idx + 1). \(window.owningApplication?.applicationName ?? "App") · \(title)")
                }
                let mic = NSButton(checkboxWithTitle: "Incluir micrófono", target: nil, action: nil)
                mic.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
                mic.state = .off
                let options = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 56))
                options.addSubview(picker)
                options.addSubview(mic)
                let alert = NSAlert()
                alert.messageText = "Grabar una ventana"
                alert.informativeText = "Solo se grabará la ventana seleccionada. No incluye sonido del sistema. Se guardará en Descargas al pulsar Detener y guardar."
                alert.accessoryView = options
                alert.addButton(withTitle: "Grabar")
                alert.addButton(withTitle: "Cancelar")
                NSApp.activate()
                guard alert.runModal() == .alertFirstButtonReturn, windows.indices.contains(picker.indexOfSelectedItem) else {
                    finish(nil)
                    return
                }
                let useMic = mic.state == .on
                if useMic {
                    let allowed: Bool
                    switch AVCaptureDevice.authorizationStatus(for: .audio) {
                    case .authorized: allowed = true
                    case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .audio)
                    default: allowed = false
                    }
                    guard allowed else { throw Failure("No hay permiso de micrófono. Puedes volver a iniciar sin micrófono.") }
                }
                try await begin(window: windows[picker.indexOfSelectedItem], microphone: useMic)
            } catch { finish(error.localizedDescription) }
        }
    }

    private func begin(window: SCWindow, microphone: Bool) async throws {
        let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: false)
        let base = downloads.appendingPathComponent("IA-Temporal", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let path = base.appendingPathComponent("iNexo-window-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        staging = path
        let movie = path.appendingPathComponent("recording.mp4")
        temporaryMovie = movie
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let cfg = SCStreamConfiguration()
        let pixels = filter.pointPixelScale
        let width = CGFloat(pixels) * window.frame.width
        let height = CGFloat(pixels) * window.frame.height
        let scale = min(1, 3840 / max(width, height))
        cfg.width = max(2, Int((width * scale) / 2) * 2)
        cfg.height = max(2, Int((height * scale) / 2) * 2)
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.capturesAudio = false
        cfg.captureMicrophone = microphone
        cfg.showsCursor = false
        let target = SCStream(filter: filter, configuration: cfg, delegate: self)
        let recording = SCRecordingOutputConfiguration()
        recording.outputURL = movie
        recording.outputFileType = .mp4
        let writer = SCRecordingOutput(configuration: recording, delegate: self)
        stream = target
        output = writer
        try target.addRecordingOutput(writer)
        try await target.startCapture()
        guard stream === target, !stopping else { return }
        showControls(microphone: microphone)
        let endsBy = Date().addingTimeInterval(3600)
        timeout = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let output = self.output else { return }
                if Date() >= endsBy || output.recordedFileSize > 2_000_000_000 {
                    self.stop(save: true)
                }
            }
        }
        timeout?.tolerance = 1
    }

    private func showControls(microphone: Bool) {
        let controls = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 82),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        controls.title = microphone ? "Grabando ventana · Micrófono" : "Grabando ventana · Sin micrófono"
        controls.level = .floating
        controls.isReleasedWhenClosed = false
        controls.hidesOnDeactivate = false
        controls.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controls.delegate = self
        let stop = NSButton(title: "Detener y guardar", target: self, action: #selector(save))
        stop.frame = NSRect(x: 14, y: 23, width: 176, height: 36)
        let cancel = NSButton(title: "Descartar", target: self, action: #selector(discard))
        cancel.frame = NSRect(x: 196, y: 23, width: 119, height: 36)
        controls.contentView?.addSubview(stop)
        controls.contentView?.addSubview(cancel)
        if let frame = NSScreen.main?.visibleFrame {
            controls.setFrameTopLeftPoint(NSPoint(x: frame.maxX - 346, y: frame.maxY - 30))
        } else { controls.center() }
        panel = controls
        controls.orderFrontRegardless()
    }

    @objc private func save() { stop(save: true) }
    @objc private func discard() { stop(save: false) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { discard(); return false }

    private func stop(save: Bool) {
        guard !stopping, let stream else { return }
        stopping = true
        keep = save
        timeout?.invalidate()
        panel?.orderOut(nil)
        finalization = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.finish("No se pudo finalizar la grabación. No se guardó un archivo incompleto.") }
        }
        Task {
            do { try await stream.stopCapture() }
            catch { if self.stream === stream { finish(error.localizedDescription) } }
        }
    }

    private func publish() throws {
        guard started, let temporaryMovie,
              let values = try? temporaryMovie.resourceValues(forKeys: [.fileSizeKey]), (values.fileSize ?? 0) > 0 else {
            throw Failure("La ventana no llegó a producir una grabación.")
        }
        let downloads = temporaryMovie.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "Grabación-ventana-" + f.string(from: Date())
        for n in 0..<1000 {
            let file = downloads.appendingPathComponent(name + (n == 0 ? "" : "-\(n)") + ".mp4")
            do { try FileManager.default.linkItem(at: temporaryMovie, to: file); return }
            catch where (error as NSError).code == NSFileWriteFileExistsError { continue }
        }
        throw Failure("No se encontró un nombre libre en Descargas.")
    }

    private func finish(_ message: String?) {
        timeout?.invalidate()
        finalization?.invalidate()
        panel?.orderOut(nil)
        panel = nil
        output = nil
        let previous = stream
        stream = nil
        if !stopping, let previous { Task { try? await previous.stopCapture() } }
        if let staging { try? FileManager.default.removeItem(at: staging) }
        staging = nil
        temporaryMovie = nil
        pending = false
        stopping = false
        started = false
        keep = false
        if let message {
            let alert = NSAlert()
            alert.messageText = "Grabación de ventana"
            alert.informativeText = message
            NSApp.activate()
            alert.runModal()
        }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in if self.output === recordingOutput { self.started = true } }
    }
    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard self.output === recordingOutput else { return }
            do {
                if self.keep { try self.publish() }
                self.finish(nil)
            } catch { self.finish(error.localizedDescription) }
        }
    }
    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in if self.output === recordingOutput { self.finish(error.localizedDescription) } }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in if self.stream === stream { self.finish(error.localizedDescription) } }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
}
