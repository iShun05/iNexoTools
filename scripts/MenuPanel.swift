import AppKit
import SwiftUI
import OSLog

private typealias MenuAction = @convention(c) (UnsafePointer<CChar>) -> Void
private typealias MenuState = @convention(c) () -> Int32

private let panelRadius: CGFloat = 17

@_cdecl("inexo_install_menu")
public func inexoInstallMenu(_ action: @escaping @convention(c) (UnsafePointer<CChar>) -> Void,
                            _ state: @escaping @convention(c) () -> Int32,
                            _ preview: Int32) -> Int32 {
    guard #available(macOS 13.0, *) else { return 0 }
    DispatchQueue.main.async {
        _ = AwakeController.shared
        AwakeCommands.shared.install()
        inexoHistoryInitialize()
        if CommandLine.arguments.contains("--verify-mac-fixes") {
            macFixesSmokeTest()
        } else if preview == 0 {
            _ = MacDockFixes.shared
            MacFixPreferences.restoreInputIfEnabled()
        }
        if CommandLine.arguments.contains("--verify-awake") { awakeSmokeTest() }
        let controller = TrayPanel(action: action, state: state, preview: preview != 0)
        TrayPanel.shared = controller
        if preview != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { controller.toggle() }
        }
    }
    return 1
}

@_cdecl("inexo_menu_toggle")
public func inexoMenuToggle() {
    guard #available(macOS 13.0, *) else { return }
    DispatchQueue.main.async { TrayPanel.shared?.toggle() }
}

@available(macOS 13.0, *)
@MainActor private final class ToolsWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
}

@available(macOS 13.0, *)
@MainActor private final class TrayPanel: NSObject, NSWindowDelegate {
    static var shared: TrayPanel?
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var window: ToolsWindow?
    private let action: MenuAction
    private let state: MenuState
    private let preview: Bool

    init(action: @escaping MenuAction, state: @escaping MenuState, preview: Bool) {
        self.action = action
        self.state = state
        self.preview = preview
        super.init()
        if let button = item.button {
            let icon = Bundle.main.url(forResource: "TrayIcon", withExtension: "png")
                .flatMap { NSImage(contentsOf: $0) }
                ?? NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "iNexoTools")
            icon?.isTemplate = true
            icon?.size = NSSize(width: 21, height: 21)
            button.image = icon
            button.toolTip = "iNexoTools"
            button.setAccessibilityLabel("iNexoTools")
            button.target = self
            button.action = #selector(toggle)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if !preview { window?.close() }
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    @objc func toggle() {
        if let window { window.close(); return }
        let button = item.button
        let hostWindow = button?.window
        guard let screen = hostWindow?.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let anchor = hostWindow.flatMap { host -> NSRect? in
            guard let button else { return nil }
            let frame = host.convertToScreen(button.convert(button.bounds, to: nil))
            // A hidden or not-yet-laid-out status item can report the origin.
            guard frame.width > 0, frame.midX >= visible.minX, frame.midX <= visible.maxX,
                  frame.minY >= visible.maxY - 50, frame.minY <= screen.frame.maxY else { return nil }
            return frame
        }
        let size = NSSize(width: min(462, visible.width - 14),
                          height: min(594, visible.height - 18))
        let x = min(max((anchor?.midX ?? (visible.maxX - size.width / 2)) - size.width / 2,
                        visible.minX + 6), visible.maxX - size.width - 6)
        let top = min(anchor?.minY ?? visible.maxY, visible.maxY)
        let rect = NSRect(x: x, y: max(visible.minY + 6, top - size.height - 5),
                          width: size.width, height: size.height)
        let panel = ToolsWindow(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.title = "iNexoTools · Panel"
        panel.setAccessibilityLabel("Panel de iNexoTools")
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = panelRadius
        background.layer?.masksToBounds = true
        let content = NSHostingView(rootView: ToolsPanel(flags: state(), size: size, canTheme: Bundle.main.url(forResource: "PersonalCanTheme", withExtension: "flag") != nil) { [weak self] id in
            guard let self else { return }
            self.window?.close()
            id.withCString { self.action($0) }
        })
        content.frame = background.bounds
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        panel.contentView = background
        window = panel
        panel.makeKeyAndOrderFront(nil)
        if preview && !panel.isVisible { panel.orderFrontRegardless() }
        let logger = Logger(subsystem: "dev.inexo.screenshot", category: "MenuPanel")
        if panel.isVisible { logger.notice("Anchored tools panel shown") }
        else { logger.error("Anchored tools panel unavailable") }
    }
}

@available(macOS 13.0, *)
private struct ToolsPanel: View {
    enum Tab: String, CaseIterable {
        case capture = "Captura"
        case recent = "Reciente"
        case awake = "Reposo"
        case processes = "Procesos"
        case mac = "Mac"
        case settings = "Ajustes"

        var tint: Color {
            switch self {
            case .capture: return Color(red: 0.62, green: 0.67, blue: 0.70)
            case .recent: return Color(red: 0.40, green: 0.72, blue: 0.23)
            case .awake: return Color(red: 0.90, green: 0.48, blue: 0.17)
            case .processes: return Color(red: 0.65, green: 0.47, blue: 0.79)
            case .mac: return Color(red: 0.88, green: 0.44, blue: 0.50)
            case .settings: return Color(red: 0.22, green: 0.63, blue: 0.78)
            }
        }

        var canFill: Color {
            switch self {
            case .capture: return Color(red: 0.89, green: 0.91, blue: 0.92)
            case .recent: return Color(red: 0.13, green: 0.15, blue: 0.13)
            case .awake: return Color(red: 0.97, green: 0.62, blue: 0.27)
            case .processes: return Color(red: 0.72, green: 0.55, blue: 0.86)
            case .mac: return Color(red: 0.94, green: 0.55, blue: 0.60)
            case .settings: return Color(red: 0.29, green: 0.72, blue: 0.83)
            }
        }
        var symbol: String {
            switch self {
            case .capture: return "viewfinder"
            case .recent: return "clock"
            case .awake: return "moon"
            case .processes: return "waveform.path"
            case .mac: return "macwindow"
            case .settings: return "gearshape"
            }
        }

        var footer: (symbol: String, text: String) {
            switch self {
            case .capture, .recent: return ("doc.on.clipboard", "Destino: portapapeles")
            case .awake: return ("moon", "Perfiles de reposo")
            case .processes: return ("waveform.path", "Métricas locales")
            case .mac: return ("macwindow", "Ajustes de macOS")
            case .settings: return ("gearshape", "Preferencias de iNexoTools")
            }
        }
    }

    let flags: Int32
    let size: NSSize
    let canTheme: Bool
    let invoke: (String) -> Void
    @State private var tab: Tab = .capture
    @State private var hoverID: String?
    private var accent: Color {
        canTheme ? tab.tint : Color.accentColor
    }
    private let grid = [
        GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            tabs
            Group {
                switch tab {
                case .capture: capture
                case .recent: ScrollView { recent }
                case .awake: AwakePane(model: AwakeController.shared)
                case .processes: ProcessesPane()
                case .mac: ScrollView { MacFixesPane().frame(maxWidth: .infinity, alignment: .leading) }
                case .settings: ScrollView { settings }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .padding(15)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .overlay {
            RoundedRectangle(cornerRadius: panelRadius)
                .strokeBorder(.primary.opacity(0.13), lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Group {
                if canTheme {
                    CanBadge(fill: Tab.capture.canFill, tint: Tab.capture.tint)
                        .frame(width: 19, height: 28)
                } else {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: 35, height: 35)
            .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("iNexoTools").font(.system(size: 17, weight: .semibold))
                Text("Utilidades de la barra de menús")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
        }
        .layoutPriority(1)
    }

    private var tabs: some View {
        HStack(spacing: 3) {
            ForEach(Tab.allCases, id: \.self) { target in
                let selected = tab == target
                Button { tab = target } label: {
                    VStack(spacing: 4) {
                        if canTheme {
                            CanBadge(fill: target.canFill, tint: target.tint)
                                .frame(width: 14, height: 20)
                                .rotationEffect(.degrees(-11))
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: target.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .accessibilityHidden(true)
                        }
                        Text(target.rawValue).font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.82)
                    }
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .background(selected ? accent.opacity(0.15) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(accent.opacity(0.37), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(target.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("tab-" + target.rawValue.lowercased())
            }
        }
        .padding(3)
        .layoutPriority(1)
        .background(.primary.opacity(0.058), in: RoundedRectangle(cornerRadius: 10))
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: tab.footer.symbol).accessibilityHidden(true)
            Text(tab.footer.text)
            Spacer()
            Button { invoke("downloads") } label: {
                Label("Descargas", systemImage: "arrow.down.to.line")
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.primary)
            .accessibilityLabel("Abrir Descargas")
        }
        .font(.system(size: 11)).foregroundStyle(.secondary).layoutPriority(1)
    }

    private var capture: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                section("CAPTURAR")
                LazyVGrid(columns: grid, spacing: 8) {
                    tile("Área", "viewfinder", "save-area")
                    tile("Ventana", "macwindow", "save-window")
                    tile("Pantalla", "display", "save-full")
                    tile("En 5 segundos", "timer", "save-delay")
                }
                tile("Captura con desplazamiento", "scroll", "scroll-capture")
                section("TEXTO Y PRIVACIDAD")
                LazyVGrid(columns: grid, spacing: 8) {
                    tile("Extraer texto", "text.viewfinder", "ocr-copy")
                    tile("Capturar y censurar", "rectangle.dashed", "redact-area")
                    tile("Tabla a CSV", "tablecells", "csv-area")
                    tile("Leer QR", "qrcode.viewfinder", "qr-area")
                }
                section("GRABAR")
                tile("Solo una ventana…", "macwindow", "record-window")
                LazyVGrid(columns: grid, spacing: 8) {
                    tile("Grabar área", "record.circle", "record")
                    tile("Grabar pantalla", "record.circle.fill", "record-full")
                }
                section("VENTANAS FLOTANTES")
                LazyVGrid(columns: grid, spacing: 8) {
                    tile("Nota flotante", "note.text", "note")
                    tile("Vista en directo", "pip", "pin-window")
                }
            }
            .padding(.trailing, 2)
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 8) {
            section("ÚLTIMA CAPTURA")
            if flags & 1 == 0 {
                Text("Aquí aparecerán las acciones de la última captura de esta sesión.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
            }
            tile("Historial de capturas", "clock.arrow.circlepath", "capture-history")
            tile("Abrir editor", "pencil.and.outline", "local-editor")
            tile("Copiar al portapapeles", "doc.on.doc", "copy-last", active: flags & 1 != 0)
            tile("Guardar PNG en Descargas", "arrow.down.to.line", "save-last", active: flags & 1 != 0)
            tile("Repetir último modo", "arrow.clockwise", "repeat", active: flags & 1 != 0)
            tile("Abrir último PNG guardado", "doc", "last", active: flags & 2 != 0)
            tile("Cerrar vista en directo", "pip.exit", "pin-clear")
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 7) {
            section("APLICACIÓN")
            tile(flags & 4 != 0 ? "Desactivar inicio automático" : "Activar inicio automático",
                 "power", "login")
            tile("Permiso de grabación de pantalla", "lock.shield", "permissions")
            tile("Diagnóstico", "waveform.path.ecg", "diagnostics")
            section("ATAJOS DE CAPTURA")
            LazyVGrid(columns: grid, spacing: 7) {
                tile("⌘ ⌥ ⇧ 4", "keyboard", "shortcut-1")
                tile("⌃ ⌥ ⇧ 4", "keyboard", "shortcut-2")
                tile("⌘ ⇧ 3 · 4 · 5", "command", "shortcut-3")
                    .help("Sustituye a las capturas de macOS: 3 pantalla, 4 área, 5 panel")
                tile("Desactivar atajo", "keyboard.chevron.compact.down", "shortcut-0")
            }
            tile("Salir de iNexoTools", "rectangle.portrait.and.arrow.right", "quit")
        }
    }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).tracking(0.95)
            .foregroundStyle(.secondary)
    }

    private func tile(_ title: String, _ symbol: String, _ id: String, active: Bool = true) -> some View {
        Button { invoke(id) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(accent).frame(width: 15).accessibilityHidden(true)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.84)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 31)
            .background(.primary.opacity(hoverID == id && active ? 0.105 : 0.042),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.primary.opacity(hoverID == id && active ? 0.18 : 0.075), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(active ? 1 : 0.42)
        .disabled(!active)
        .onHover { inside in
            if inside { hoverID = id } else if hoverID == id { hoverID = nil }
        }
        .accessibilityIdentifier(id)
    }
}

@available(macOS 13.0, *)
private struct CanBadge: View {
    let fill: Color
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let body = Path { p in
                p.move(to: CGPoint(x: 0.27*w, y: 0.13*h))
                p.addLine(to: CGPoint(x: 0.73*w, y: 0.13*h))
                p.addQuadCurve(to: CGPoint(x: 0.87*w, y: 0.26*h), control: CGPoint(x: 0.86*w, y: 0.19*h))
                p.addLine(to: CGPoint(x: 0.87*w, y: 0.81*h))
                p.addQuadCurve(to: CGPoint(x: 0.70*w, y: 0.92*h), control: CGPoint(x: 0.87*w, y: 0.89*h))
                p.addLine(to: CGPoint(x: 0.30*w, y: 0.92*h))
                p.addQuadCurve(to: CGPoint(x: 0.13*w, y: 0.81*h), control: CGPoint(x: 0.13*w, y: 0.89*h))
                p.addLine(to: CGPoint(x: 0.13*w, y: 0.26*h))
                p.addQuadCurve(to: CGPoint(x: 0.27*w, y: 0.13*h), control: CGPoint(x: 0.14*w, y: 0.19*h))
                p.closeSubpath()
            }
            context.fill(body, with: .color(fill))
            context.stroke(body, with: .color(tint.opacity(0.82)), lineWidth: 0.6)
            let rim = Path(roundedRect: CGRect(x: 0.23*w, y: 0.08*h, width: 0.54*w, height: 0.09*h), cornerRadius: 0.7)
            context.fill(rim, with: .color(Color(red: 0.75, green: 0.78, blue: 0.79)))
        }
    }
}
