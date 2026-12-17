import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI

enum MacWindowZone: CaseIterable {
    case browser, reading, notes, chat, other

    static func forBundle(_ id: String) -> Self {
        switch id.lowercased() {
        case "com.apple.safari", "com.brave.browser", "com.google.chrome", "com.microsoft.edgemac",
             "org.mozilla.firefox", "company.thebrowser.browser", "org.mozilla.firefoxdeveloperedition": return .browser
        case "com.apple.preview", "com.apple.ibooksx", "com.apple.music", "com.spotify.client": return .reading
        case "com.apple.notes", "com.apple.mail", "md.obsidian", "com.microsoft.outlook": return .notes
        case "com.hnc.discord", "com.openai.chat", "com.anthropic.claudefordesktop", "net.whatsapp.whatsapp",
             "com.tinyspeck.slackmacgap", "ru.keepcoder.telegram", "com.microsoft.teams2": return .chat
        default: return .other
        }
    }

    func frame(in visible: CGRect, index: Int) -> CGRect {
        let b = visible.insetBy(dx: 10, dy: 10)
        let gap: CGFloat = 10
        let w = (b.width - gap) / 2, h = (b.height - gap) / 2
        let step = CGFloat(min(max(0, index), 4)) * 16
        switch self {
        case .browser: return CGRect(x: b.minX + step, y: b.minY + step, width: w, height: h)
        case .reading: return CGRect(x: b.maxX - w - step, y: b.minY + step, width: w, height: h)
        case .notes: return CGRect(x: b.minX + step, y: b.maxY - h - step, width: w, height: h)
        case .chat: return CGRect(x: b.maxX - w - step, y: b.maxY - h - step, width: w, height: h)
        case .other:
            let cw = b.width * 0.66, ch = b.height * 0.70
            return CGRect(x: min(b.maxX - cw, b.midX - cw / 2 + step),
                          y: min(b.maxY - ch, b.midY - ch / 2 + step), width: cw, height: ch)
        }
    }
}

@MainActor final class MacWindowFixes: ObservableObject {
    static let shared = MacWindowFixes()
    private struct Window {
        let element: AXUIElement
        let frame: CGRect
        let screenIndex: Int
        let zone: MacWindowZone
        let pid: pid_t
    }
    private struct Change {
        let element: AXUIElement
        let previous: CGRect
        let applied: CGRect
    }
    @Published private(set) var hasUndo = false
    private var undo: [Change] = []
    private var busy = false

    private func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &result) == .success ? result : nil
    }
    private func rect(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size), size.width >= 80, size.height >= 60 else { return nil }
        return CGRect(origin: point, size: size)
    }
    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        [a.minX-b.minX, a.minY-b.minY, a.width-b.width, a.height-b.height].allSatisfy { abs($0) <= 8 }
    }
    private func apply(_ target: CGRect, to window: AXUIElement) {
        var origin = target.origin
        var size = target.size
        guard let p = AXValueCreate(.cgPoint, &origin), let s = AXValueCreate(.cgSize, &size) else { return }
        // Some apps clamp a resize to its old screen until first moved.
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
    }
    private func screens() -> [CGRect] {
        let displays = NSScreen.screens
        guard let top = displays.first?.frame.maxY else { return [] }
        return displays.map { screen in
            let f = screen.visibleFrame
            return CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height)
        }
    }
    private func candidates(_ displays: [CGRect]) -> [Window] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        var order: [pid_t] = []
        var visible: [pid_t: [CGRect]] = [:]
        for item in info {
            guard item[kCGWindowLayer as String] as? Int == 0,
                  let pid = item[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let bounds = item[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let w = bounds["Width"], let h = bounds["Height"], w >= 80, h >= 60 else { continue }
            if visible[pid] == nil { order.append(pid) }
            visible[pid, default: []].append(CGRect(x: x, y: y, width: w, height: h))
        }
        var windows: [Window] = []
        for pid in order.prefix(16) {
            guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  !app.isHidden else { continue }
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.18)
            guard let elements = attr(ax, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for window in elements.prefix(12) {
                guard windows.count < 32,
                      attr(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                      attr(window, kAXMinimizedAttribute) as? Bool != true,
                      attr(window, "AXFullScreen") as? Bool != true,
                      let frame = rect(window),
                      visible[pid, default: []].contains(where: { Self.near($0, frame) }) else { continue }
                var move = DarwinBoolean(false), resize = DarwinBoolean(false)
                guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &move) == .success, move.boolValue,
                      AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &resize) == .success, resize.boolValue else { continue }
                let sx = displays.indices.max { lhs, rhs in
                    let a = displays[lhs].intersection(frame), b = displays[rhs].intersection(frame)
                    return (a.isNull ? 0 : a.width*a.height) < (b.isNull ? 0 : b.width*b.height)
                }
                guard let sx, !displays[sx].intersection(frame).isEmpty else { continue }
                windows.append(Window(element: window, frame: frame, screenIndex: sx,
                                      zone: .forBundle(app.bundleIdentifier ?? ""), pid: pid))
            }
        }
        return windows
    }
    func perform(_ action: Int) -> String {
        guard AXIsProcessTrusted() else { return "Activa Accesibilidad para ordenar o maximizar ventanas." }
        guard !busy else { return "Ya se está ajustando otra ventana." }
        busy = true
        defer { busy = false }
        let displays = screens()
        guard !displays.isEmpty else { return "No se encontró una pantalla activa." }
        var windows = candidates(displays)
        if action == 0, let front = windows.first {
            let focus = AXUIElementCreateApplication(front.pid)
            if let raw = attr(focus, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID(),
               let match = windows.first(where: { CFEqual($0.element, raw) }) { windows = [match] }
            else { windows = [front] }
        }
        guard !windows.isEmpty else { return "No hay ventanas normales visibles en este espacio." }
        var steps: [Int: [MacWindowZone: Int]] = [:]
        var changes: [Change] = []
        for w in windows {
            let step = steps[w.screenIndex, default: [:]][w.zone, default: 0]
            steps[w.screenIndex, default: [:]][w.zone] = step + 1
            let available = displays[w.screenIndex]
            let target = action == 2 ? w.zone.frame(in: available, index: step) : available
            guard !Self.near(w.frame, target) else { continue }
            apply(target, to: w.element)
            if let result = rect(w.element), !Self.near(result, w.frame) {
                changes.append(Change(element: w.element, previous: w.frame, applied: result))
            }
        }
        guard !changes.isEmpty else { return "Las ventanas ya están colocadas o sus apps no admiten el cambio." }
        undo = changes
        hasUndo = true
        return changes.count == 1 ? "1 ventana ajustada." : "\(changes.count) ventanas ajustadas."
    }
    func revert() -> String {
        guard AXIsProcessTrusted() else { return "Se necesita Accesibilidad para deshacer el ajuste." }
        var count = 0
        for change in undo.reversed() {
            if let current = rect(change.element), Self.near(current, change.applied) {
                apply(change.previous, to: change.element)
                if let result = rect(change.element), Self.near(result, change.previous) { count += 1 }
            }
        }
        undo.removeAll()
        hasUndo = false
        return count == 0 ? "Ninguna ventana seguía en la posición aplicada." : "Ajuste deshecho en \(count) ventana(s)."
    }
}

@MainActor enum MacFixPreferences {
    static let finderKey = "MacFixes.FinderCut"
    static let scrollKey = "MacFixes.MouseWheel"
    static func restoreInputIfEnabled() {
        guard AXIsProcessTrusted() else { return }
        let d = UserDefaults.standard
        let finder = d.bool(forKey: finderKey), wheel = d.bool(forKey: scrollKey)
        if (finder || wheel) && !companionRunning { _ = MacInputFixes.shared.set(finderCut: finder, mouseWheel: wheel) }
    }
    static var companionRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apotenza.SimpleMacFixes").isEmpty
    }
}

@available(macOS 13.0, *)
@MainActor struct MacFixesPane: View {
    @ObservedObject private var windows = MacWindowFixes.shared
    @State private var finder = UserDefaults.standard.bool(forKey: MacFixPreferences.finderKey)
    @State private var wheel = UserDefaults.standard.bool(forKey: MacFixPreferences.scrollKey)
    @State private var instant = MacDockFixes.shared.isInstant
    @State private var fit = MacDockFixes.shared.isFit
    @State private var trusted = AXIsProcessTrusted()
    @State private var status = ""
    private let tint = Color(red: 0.82, green: 0.42, blue: 0.47)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if !trusted {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Accesibilidad desactivada").font(.caption.weight(.semibold))
                        Text("Para ventanas, teclado y ratón.").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("Abrir") {
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                        if !trusted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }.accessibilityLabel("Abrir Accesibilidad")
                    Button("Comprobar") {
                        trusted = AXIsProcessTrusted()
                        MacFixPreferences.restoreInputIfEnabled()
                        status = trusted ? "Accesibilidad activa." : "Aún no está activa."
                    }
                }.controlSize(.small).padding(8)
                 .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            }
            group("Ventanas", icon: "macwindow.on.rectangle") {
                action("Maximizar ventana activa", "Con Dock y barra de menús visibles", icon: "arrow.up.left.and.arrow.down.right") { status = windows.perform(0) }
                divider
                action("Ordenar por tipo", "Coloca las ventanas visibles en su pantalla", icon: "rectangle.split.2x2") { status = windows.perform(2) }
                divider
                action("Maximizar todas", "Solo las ventanas visibles del espacio actual", icon: "rectangle.expand.vertical") { status = windows.perform(1) }
                if windows.hasUndo {
                    divider
                    action("Deshacer ajuste", "Respeta las que moviste después", icon: "arrow.uturn.backward") { status = windows.revert() }
                }
            }
            group("Teclado y ratón", icon: "keyboard") {
                toggle("Cortar archivos en Finder", "⌘X y ⌘V para moverlos", icon: "scissors", value: Binding(get: {finder}, set: { setInput(finder: $0, wheel: wheel) }))
                divider
                toggle("Rueda clásica", "Solo rueda física por pasos; no el trackpad", icon: "computermouse", value: Binding(get: {wheel}, set: { setInput(finder: finder, wheel: $0) }))
            }
            group("Dock", icon: "dock.rectangle") {
                toggle("Aparición instantánea", "Solo si ya tienes el Dock oculto", icon: "bolt", value: Binding(get: {instant}, set: { setDock(instant: $0) }))
                divider
                toggle("Tamaño adaptado", "Ajusta el tamaño al monitor principal", icon: "arrow.up.left.and.down.right.magnifyingglass", value: Binding(get: {fit}, set: { setDock(fit: $0) }))
            }
            if !status.isEmpty {
                Label(status, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.updatesFrequently)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func setInput(finder newFinder: Bool, wheel newWheel: Bool) {
        if newFinder || newWheel {
            guard !MacFixPreferences.companionRunning else {
                status = "Cierra Simple Mac Fixes antes de activar estos interruptores para evitar que ambos intercepten el mismo gesto."
                return
            }
            guard AXIsProcessTrusted() else { trusted = false; status = "Activa Accesibilidad primero."; return }
            trusted = true
        }
        guard MacInputFixes.shared.set(finderCut: newFinder, mouseWheel: newWheel) else {
            status = "macOS no permitió activar la entrada. Revisa Accesibilidad y vuelve a abrir iNexoTools."
            return
        }
        finder = newFinder
        wheel = newWheel
        UserDefaults.standard.set(newFinder, forKey: MacFixPreferences.finderKey)
        UserDefaults.standard.set(newWheel, forKey: MacFixPreferences.scrollKey)
        status = "Preferencias de entrada guardadas."
    }
    private func setDock(instant newInstant: Bool? = nil, fit newFit: Bool? = nil) {
        if (newInstant == true || newFit == true) && MacFixPreferences.companionRunning {
            status = "Cierra Simple Mac Fixes antes de activar los ajustes del Dock para evitar conflictos."
            return
        }
        do {
            if let newInstant { try MacDockFixes.shared.setInstant(newInstant) }
            if let newFit { try MacDockFixes.shared.setFit(newFit) }
            instant = MacDockFixes.shared.isInstant
            fit = MacDockFixes.shared.isFit
            status = "Ajuste del Dock guardado."
        } catch { status = error.localizedDescription }
    }

    private var divider: some View { Divider().padding(.leading, 35) }
    private func group<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: icon)
                .font(.system(size: 10, weight: .semibold)).textCase(.uppercase).tracking(0.65)
                .foregroundStyle(.secondary).padding(.leading, 3).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .padding(.horizontal, 9)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
                .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.primary.opacity(0.075)) }
        }
    }
    private func row(_ title: String, _ detail: String, icon: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(tint).font(.system(size: 12, weight: .medium))
                .frame(width: 23, height: 23).background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5)
    }
    private func action(_ title: String, _ detail: String, icon: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack {
                row(title, detail, icon: icon); Spacer()
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func toggle(_ title: String, _ detail: String, icon: String, value: Binding<Bool>) -> some View {
        HStack {
            row(title, detail, icon: icon)
            Spacer(minLength: 6)
            Toggle(title, isOn: value).labelsHidden()
                .accessibilityLabel(title).accessibilityHint(detail)
                .toggleStyle(.switch).controlSize(.mini).tint(tint)
        }
    }
}

@MainActor func macFixesSmokeTest() {
    let area = CGRect(x: -1920, y: 120, width: 1920, height: 1040)
    precondition(MacWindowZone.forBundle("com.brave.Browser") == .browser)
    precondition(MacWindowZone.forBundle("net.whatsapp.WhatsApp") == .chat)
    for zone in MacWindowZone.allCases {
        for step in [0, 1, 4, 25] {
            let rect = zone.frame(in: area, index: step)
            precondition(!rect.isEmpty && area.contains(rect))
        }
    }
    precondition(MacWindowZone.browser.frame(in: area, index: 0).minY <
                 MacWindowZone.notes.frame(in: area, index: 0).minY)
    precondition(!MacWindowFixes.near(area, area.offsetBy(dx: 20, dy: 0)))
    print("MAC_FIXES_SELFTEST_OK")
}
