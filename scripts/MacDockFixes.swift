import AppKit
import CoreFoundation
import Darwin

/// Opt-in user preferences only. The Dock's private implementation is never called.
/// No changes occur when iNexoTools launches or merely displays the menu.
@MainActor final class MacDockFixes {
    static let shared = MacDockFixes(
        defaults: .standard,
        read: { key in
            let domain = "com.apple.dock" as CFString
            _ = CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            return CFPreferencesCopyValue(key as CFString, domain,
                                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        },
        write: { values in
            let domain = "com.apple.dock" as CFString
            for (key, value) in values {
                CFPreferencesSetValue(key as CFString, value as CFPropertyList?, domain,
                                      kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            }
            return CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        },
        width: { NSScreen.screens.first?.frame.width },
        reload: {
            // Restart only this login session's Dock; launchd relaunches it normally.
            if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first(where: { !$0.isTerminated && $0.processIdentifier > 1 }) {
                _ = Darwin.kill(dock.processIdentifier, SIGTERM)
            }
        },
        trackDisplays: true
    )

    private static let instantKey = "MacFixes.Dock.Instant.v1"
    private static let fitKey = "MacFixes.Dock.Fit.v1"
    private static let tile = "tilesize"
    private let defaults: UserDefaults
    private let read: (String) -> Any?
    private let write: ([(String, Any?)]) -> Bool
    private let width: () -> CGFloat?
    private let reload: () -> Void
    private let trackDisplays: Bool
    private var screenObserver: NSObjectProtocol?

    init(defaults: UserDefaults, read: @escaping (String) -> Any?,
         write: @escaping ([(String, Any?)]) -> Bool, width: @escaping () -> CGFloat?,
         reload: @escaping () -> Void, trackDisplays: Bool = false) {
        self.defaults = defaults
        self.read = read
        self.write = write
        self.width = width
        self.reload = reload
        self.trackDisplays = trackDisplays
        updateObserver()
    }

    var isInstant: Bool { defaults.dictionary(forKey: Self.instantKey) != nil }
    var isFit: Bool { defaults.dictionary(forKey: Self.fitKey) != nil }
    var isDockHidden: Bool { (read("autohide") as? NSNumber)?.boolValue ?? false }

    enum DockError: LocalizedError {
        case notHidden, displayUnavailable, cannotSave
        var errorDescription: String? {
            switch self {
            case .notHidden: return "Activa primero «Ocultar y mostrar el Dock automáticamente» en Ajustes del Sistema."
            case .displayUnavailable: return "No se pudo identificar la pantalla principal."
            case .cannotSave: return "macOS no confirmó el cambio en las preferencias del Dock."
            }
        }
    }

    func setInstant(_ enabled: Bool) throws {
        if enabled {
            guard !isInstant else { return }
            guard isDockHidden else { throw DockError.notHidden }
            try apply([("autohide-delay", 0), ("autohide-time-modifier", 0)], snapshot: Self.instantKey)
        } else {
            try restore(snapshot: Self.instantKey)
        }
    }

    func setFit(_ enabled: Bool) throws {
        if enabled {
            guard !isFit else { return }
            guard let screenWidth = width() else { throw DockError.displayUnavailable }
            try apply([(Self.tile, Self.size(for: screenWidth))], snapshot: Self.fitKey)
        } else {
            try restore(snapshot: Self.fitKey)
        }
        updateObserver()
    }

    /// Logical points keep HiDPI displays from getting an oversized Dock.
    static func size(for width: CGFloat) -> Double {
        width < 1440 ? 32 : width < 1920 ? 48 : 64
    }

    private func isCurrent(_ key: String, _ applied: Double) -> Bool {
        guard let value = read(key) as? NSNumber else { return false }
        return abs(value.doubleValue - applied) < 0.0001
    }

    private func apply(_ values: [(String, Double)], snapshot: String) throws {
        var entries: [String: [String: Any]] = [:]
        for (key, applied) in values {
            var entry: [String: Any] = ["applied": applied]
            entry["original"] = read(key) // Missing key restores the system default.
            entries[key] = entry
        }
        defaults.set(entries, forKey: snapshot)
        let changed = values.filter { !isCurrent($0.0, $0.1) }
        guard !changed.isEmpty else { return }
        guard write(changed.map { ($0.0, NSNumber(value: $0.1)) }) else {
            let originals = changed.map { ($0.0, entries[$0.0]?["original"]) }
            if write(originals) { defaults.removeObject(forKey: snapshot) }
            throw DockError.cannotSave
        }
        reload()
    }

    private func restore(snapshot: String) throws {
        guard let entries = defaults.dictionary(forKey: snapshot) as? [String: [String: Any]] else { return }
        let changes: [(String, Any?)] = entries.compactMap { key, entry in
            guard let applied = entry["applied"] as? Double, isCurrent(key, applied) else { return nil }
            let original = entry["original"]
            if let prior = original as? NSNumber, abs(prior.doubleValue - applied) < 0.0001 { return nil }
            return (key, original)
        }
        if !changes.isEmpty && !write(changes) { throw DockError.cannotSave }
        defaults.removeObject(forKey: snapshot)
        if !changes.isEmpty { reload() }
    }

    private func updateObserver() {
        guard trackDisplays else { return }
        if isFit, screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.fitNewDisplay() }
            }
        } else if !isFit, let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }

    // Re-fit only if our previous value still owns the preference. Manual changes win.
    private func fitNewDisplay() {
        guard let screenWidth = width(),
              var entries = defaults.dictionary(forKey: Self.fitKey) as? [String: [String: Any]],
              var entry = entries[Self.tile], let last = entry["applied"] as? Double else { return }
        guard isCurrent(Self.tile, last) else {
            defaults.removeObject(forKey: Self.fitKey)
            updateObserver()
            return
        }
        let desired = Self.size(for: screenWidth)
        guard desired != last, write([(Self.tile, NSNumber(value: desired))]) else { return }
        entry["applied"] = desired
        entries[Self.tile] = entry
        defaults.set(entries, forKey: Self.fitKey)
        reload()
    }
}
