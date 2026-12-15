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
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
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
                task.arguments = ["-x", "-o", "-t", "png", "-l", String(window.windowNumber), output.path]
                task.standardError = FileHandle.nullDevice
                task.standardOutput = FileHandle.nullDevice
                try task.run()
                task.waitUntilExit()
                guard task.terminationStatus == 0,
                      let image = NSBitmapImageRep(data: try Data(contentsOf: output)),
                      let pixel = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB),
                      pixel.greenComponent > 0.6 && pixel.redComponent < 0.3 && pixel.blueComponent > 0.35
                else { log.error("Synthetic window PNG: unverified"); return }
                log.notice("Synthetic window PNG: verified")
            } catch {
                log.error("Synthetic window PNG: unavailable")
            }
        }
    }
}
