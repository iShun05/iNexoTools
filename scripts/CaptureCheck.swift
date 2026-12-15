import AppKit
import CoreGraphics
import OSLog

@_cdecl("inexo_capture_check")
public func inexoCaptureCheck() {
    DispatchQueue.main.async {
        let log = Logger(subsystem: "dev.inexo.screenshot", category: "CaptureCheck")
        guard CGPreflightScreenCaptureAccess() else {
            log.error("Synthetic window PNG: permission missing")
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "iNexoTools · Diagnóstico"
        window.backgroundColor = NSColor(srgbRed: 0.125, green: 0.75, blue: 0.5, alpha: 1)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 150))
        view.wantsLayer = true
        view.layer?.backgroundColor = window.backgroundColor.cgColor
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            defer { window.close() }
            do {
                guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                else { log.error("Synthetic window PNG: Downloads unavailable"); return }
                let folder = downloads.appendingPathComponent("IA-Temporal/iNexoCheck-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: folder) }
                let output = folder.appendingPathComponent("window.png")
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                // Capture only the app-owned test window; never read the desktop or other apps.
                task.arguments = ["-x", "-o", "-t", "png", "-l\(window.windowNumber)", output.path]
                task.standardError = FileHandle.nullDevice
                task.standardOutput = FileHandle.nullDevice
                try task.run()
                task.waitUntilExit()
                guard task.terminationStatus == 0 else {
                    log.error("Synthetic window PNG: capturer exited \(task.terminationStatus, privacy: .public)")
                    return
                }
                let png = try Data(contentsOf: output)
                guard let image = NSBitmapImageRep(data: png),
                      image.pixelsWide >= 200 && image.pixelsHigh >= 120
                else { log.error("Synthetic window PNG: invalid image"); return }
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                guard inexoPublishPNG(png, to: board), board.data(forType: .png) == png,
                      let tiff = board.data(forType: .tiff),
                      NSBitmapImageRep(data: tiff)?.pixelsWide == image.pixelsWide
                else { log.error("Synthetic capture to private clipboard: unverified"); return }
                log.notice("Synthetic capture to private clipboard: PNG and TIFF verified")

            } catch {
                log.error("Synthetic window PNG: unavailable")
            }
        }
    }
}
