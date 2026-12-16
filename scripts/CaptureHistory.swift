import AppKit
import SwiftUI
import Foundation
import ImageIO

struct InexoHistoryEntry: Identifiable {
    let url: URL
    let created: Date
    let bytes: Int
    var id: URL { url }
}

struct InexoHistoryStore {
    let directory: URL
    var maxBytes = 96 * 1024 * 1024
    var maxCount = 50
    var lifetime: TimeInterval = 7 * 86400
    private let fm = FileManager.default

    private func checkedDirectory(create: Bool = false) throws -> Bool {
        if create { try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                          attributes: [.posixPermissions: 0o700]) }
        guard let info = try? fm.attributesOfItem(atPath: directory.path),
              info[.type] as? FileAttributeType == .typeDirectory else { return false }
        return true
    }

    private func files() throws -> [InexoHistoryEntry] {
        guard try checkedDirectory() else { return [] }
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey
        ], options: [.skipsHiddenFiles]).compactMap { url in
            guard url.pathExtension == "png", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let value = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey,
                                                                 .fileSizeKey, .creationDateKey]),
                  value.isRegularFile == true, value.isSymbolicLink == false, let created = value.creationDate,
                  let bytes = value.fileSize else { return nil }
            return InexoHistoryEntry(url: url, created: created, bytes: bytes)
        }.sorted { $0.created > $1.created }
    }

    @discardableResult
    func prune(now: Date = Date()) throws -> [InexoHistoryEntry] {
        var kept: [InexoHistoryEntry] = []
        var bytes = 0
        for item in try files() {
            if now.timeIntervalSince(item.created) >= lifetime || kept.count >= maxCount ||
                item.bytes > maxBytes - bytes {
                try fm.removeItem(at: item.url)
            } else {
                bytes += item.bytes
                kept.append(item)
            }
        }
        return kept
    }

    func add(_ data: Data) throws {
        guard data.count >= 24, data.count <= min(maxBytes, 64 * 1024 * 1024),
              data.prefix(8).elementsEqual([137,80,78,71,13,10,26,10]),
              try checkedDirectory(create: true) else { return }
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        try data.write(to: url, options: [.atomic])
        do { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        catch { try? fm.removeItem(at: url); throw error }
        try prune()
    }

    func delete(_ entry: InexoHistoryEntry) throws {
        guard try files().contains(where: { $0.url == entry.url }) else { return }
        try fm.removeItem(at: entry.url)
    }

    func clear() throws {
        for entry in try files() { try fm.removeItem(at: entry.url) }
    }

    func data(_ entry: InexoHistoryEntry) throws -> Data? {
        guard let item = try prune().first(where: { $0.url == entry.url }),
              item.bytes <= min(maxBytes, 64 * 1024 * 1024) else { return nil }
        return try Data(contentsOf: item.url)
    }
}

private enum InexoHistory {
    static let key = "CaptureHistoryOptIn"
    static let queue = DispatchQueue(label: "dev.inexo.screenshot.capture-history", qos: .utility)
    static let pending = DispatchSemaphore(value: 2)
    static var store: InexoHistoryStore {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return InexoHistoryStore(directory: home.appendingPathComponent("Library/Application Support/iNexoTools/CaptureHistory", isDirectory: true))
    }
    static var enabled: Bool { UserDefaults.standard.bool(forKey: key) }
    static let timer: DispatchSourceTimer = {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(3600), leeway: .seconds(90))
        timer.setEventHandler { _ = try? store.prune() }
        timer.resume()
        return timer
    }()
}

@_cdecl("inexo_history_initialize")
public func inexoHistoryInitialize() { _ = InexoHistory.timer }

@_cdecl("inexo_history_record")
public func inexoHistoryRecord(_ bytes: UnsafePointer<UInt8>?, _ count: Int) {
    guard InexoHistory.enabled, let bytes, count >= 24, count <= 64 * 1024 * 1024,
          InexoHistory.pending.wait(timeout: .now()) == .success else { return }
    let copy = Data(bytes: bytes, count: count)
    InexoHistory.queue.async {
        defer { InexoHistory.pending.signal() }
        guard InexoHistory.enabled else { return }
        try? InexoHistory.store.add(copy)
    }
}

@_cdecl("inexo_history_open")
public func inexoHistoryOpen() {
    DispatchQueue.main.async { InexoHistoryPanel.open() }
}

@MainActor private enum InexoHistoryPanel {
    static var window: NSPanel?
    static func open() {
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = NSHostingController(rootView: CaptureHistoryView())
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
                            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "Historial de capturas"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentViewController = view
        panel.setContentSize(NSSize(width: 420, height: 360))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
    }
}

struct CaptureHistoryView: View {
    @State private var enabled = InexoHistory.enabled
    @State private var entries: [InexoHistoryEntry] = []
    @State private var confirmClear = false
    @State private var status = ""
    @State private var preview: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Conservar historial de capturas", isOn: Binding(get: { enabled }, set: { value in
                enabled = value
                UserDefaults.standard.set(value, forKey: InexoHistory.key)
                status = value ? "Se guardarán nuevas capturas copiadas." : "Ya no se guardarán capturas nuevas."
                reload()
            }))
            Text("Solo en este Mac. Se borra al cabo de 7 días; máximo 50 capturas o 96 MiB.")
                .font(.caption).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let preview {
                HStack { Spacer(); Button("Cerrar vista previa") { self.preview = nil } }
                Image(nsImage: preview).resizable().scaledToFit().frame(maxHeight: 220)
                    .accessibilityLabel("Vista previa de la captura")
            } else if entries.isEmpty {
                Spacer()
                Text("No hay capturas en el historial.").foregroundColor(.secondary)
                Spacer()
            } else {
                List(entries) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.created.formatted(date: .abbreviated, time: .standard))
                            Text(ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file))
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Ver") { show(entry) }
                        Button("Copiar") { copy(entry) }
                        Button("Borrar") {
                            perform { try InexoHistory.store.delete(entry) }
                        }
                    }.buttonStyle(.borderless)
                }
                Button("Borrar todo…") { confirmClear = true }
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundColor(.secondary) }
        }
        .padding(14)
        .frame(minWidth: 380, minHeight: 300)
        .onAppear { reload() }
        .alert("¿Borrar todo el historial?", isPresented: $confirmClear) {
            Button("Borrar", role: .destructive) { perform { try InexoHistory.store.clear() } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("No se borrarán los originales ni las capturas guardadas en Descargas.") }
    }

    private func perform(_ action: @escaping () throws -> Void) {
        InexoHistory.queue.async {
            let successful = (try? action()) != nil
            let snapshot = try? InexoHistory.store.prune()
            DispatchQueue.main.async {
                entries = snapshot ?? []
                if !successful || snapshot == nil { status = "No se pudo actualizar el historial." }
            }
        }
    }

    private func reload() { perform {} }

    private func show(_ entry: InexoHistoryEntry) {
        InexoHistory.queue.async {
            let thumbnail: CGImage? = (try? InexoHistory.store.data(entry)).flatMap {
                guard let source = CGImageSourceCreateWithData($0 as CFData, nil) else { return nil }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 720, kCGImageSourceShouldCacheImmediately: true]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
            DispatchQueue.main.async {
                if let thumbnail { preview = NSImage(cgImage: thumbnail, size: .zero) }
                else { status = "No se pudo mostrar la captura."; reload() }
            }
        }
    }

    private func copy(_ entry: InexoHistoryEntry) {
        InexoHistory.queue.async {
            let png = try? InexoHistory.store.data(entry)
            DispatchQueue.main.async {
                if let png, inexoPublishPNG(png, to: .general) { status = "Captura copiada." }
                else { status = "La captura ya no está disponible."; reload() }
            }
        }
    }
}
