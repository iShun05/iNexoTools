import AppKit
import SwiftUI
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

// No global power preferences, daemons, privileged helpers or input simulation.
// The kernel owns these assertions and releases them if this process exits.
final class AwakeAssertions {
    private var ids: [IOPMAssertionID] = []
    private(set) var display = false

    func apply(display: Bool) -> Bool {
        if !ids.isEmpty && self.display == display { return true }
        var pending: [IOPMAssertionID] = []
        let kinds = display
            ? [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep]
            : [kIOPMAssertionTypePreventUserIdleSystemSleep]
        for kind in kinds {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(kind as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "iNexoTools · Reposo" as CFString, &id)
            guard result == kIOReturnSuccess else {
                pending.forEach { _ = IOPMAssertionRelease($0) }
                return false
            }
            pending.append(id)
        }
        release()
        ids = pending
        self.display = display
        return true
    }

    func release() {
        ids.forEach { _ = IOPMAssertionRelease($0) }
        ids.removeAll()
    }

    deinit { release() }
}

@available(macOS 13.0, *)
@MainActor private func machinePower() -> (external: Bool, percent: Int?) {
    guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (false, nil) }
    let external = (IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?)
        == kIOPSACPowerValue
    guard let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() else { return (external, nil) }
    for source in sources as NSArray {
        guard let source = IOPSGetPowerSourceDescription(snapshot, source as CFTypeRef)?
            .takeUnretainedValue() as? [String: Any],
            source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            let value = source[kIOPSCurrentCapacityKey] as? Int,
            let max = source[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return (external, Int(100.0 * Double(value) / Double(max)))
    }
    return (external, nil)
}

@available(macOS 13.0, *)
private enum AwakeRule: String, CaseIterable, Identifiable {
    case off = "Desactivada", power = "Cargador conectado", screen = "Monitor externo"
    case application = "Aplicación abierta", volume = "Disco montado"
    case schedule = "Horario diario", download = "Descargas en curso"
    case idle = "Inactividad", dns = "Servidor DNS", address = "Dirección IP"
    case cpu = "Uso de CPU", usb = "USB conectado", audio = "Salida de audio"
    var id: String { rawValue }
}

enum AwakeProfile: String, CaseIterable, Identifiable {
    case downloads = "Descargas", server = "Servidor", game = "Juego"
    var id: String { rawValue }
    var keepsDisplay: Bool { self == .game }
    var requiresAC: Bool { self == .server }
    var batteryFloor: Int { self == .game ? 30 : 20 }
    var maxHours: Double { self == .server ? 8 : 2 }
    var summary: String {
        switch self {
        case .downloads: return "Hasta que terminen las descargas detectadas (máx. 2 h). Pantalla libre, se detiene al 20 % de batería."
        case .server: return "Hasta 8 h, solo con cargador y dejando que la pantalla se apague."
        case .game: return "Hasta 2 h con pantalla encendida. Se detiene al 30 % de batería."
        }
    }

    func acceptsPower(external: Bool, percent: Int?, globalAC: Bool, globalFloor: Int) -> Bool {
        if external { return true }
        return !requiresAC && !globalAC && (percent.map { $0 > max(batteryFloor, globalFloor) } ?? true)
    }
}

@available(macOS 13.0, *)
@MainActor final class AwakeController: ObservableObject {
    static let shared = AwakeController()
    private struct Session {
        var deadline: Date?
        var appID: String?
        var title: String
        var automatic = false
        var profile: AwakeProfile? = nil
        var downloadGrace: Date? = nil
    }
    @Published private var session: Session?
    @Published private(set) var message = ""
    @Published var display: Bool { didSet { persist(); recheck() } }
    @Published var floor: Int { didSet { persist(); recheck() } }
    @Published var onlyOnPower: Bool { didSet { persist(); recheck() } }
    @Published var endSound: Bool { didSet { persist() } }
    @Published private var rule: AwakeRule
    @Published private var ruleTarget: String
    @Published var from: Int { didSet { persist(); recheck() } }
    @Published var to: Int { didSet { persist(); recheck() } }
    private var suppressed = false
    private var ticker: Timer?
    private var skipRefresh = false
    private let assertions = AwakeAssertions()
    private let defaults = UserDefaults.standard
    private let workspace = NSWorkspace.shared
    private var lastRunError = false
    private var cpuTicks: (busy: UInt64, all: UInt64)?
    private var cpuMatch = false
    private var driveTimer: Timer?
    @Published private(set) var drivePath: String = ""
    @Published private(set) var driveStatus: String = ""

    private init() {
        let d = UserDefaults.standard
        display = d.bool(forKey: "awake.display")
        floor = [0,10,20,30,40,50].contains(d.integer(forKey: "awake.floor"))
            && d.object(forKey: "awake.floor") != nil ? d.integer(forKey: "awake.floor") : 20
        onlyOnPower = d.bool(forKey: "awake.acOnly")
        endSound = d.bool(forKey: "awake.sound")
        from = (d.object(forKey: "awake.from") as? Int).map { min(23, max(0, $0)) } ?? 9
        to = (d.object(forKey: "awake.to") as? Int).map { min(23, max(0, $0)) } ?? 18
        rule = AwakeRule(rawValue: d.string(forKey: "awake.rule") ?? "") ?? .off
        ruleTarget = d.string(forKey: "awake.target") ?? ""
        let center = workspace.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didMountNotification,
                     NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.recheck() }
            }
        }
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.session?.automatic == false else { return }
                self.stop("Sesión terminada al entrar en reposo.")
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.assertions.release() }
        }
        recheck()
    }

    var active: Bool { session != nil }
    var title: String { session?.title ?? "Reposo normal" }
    var deadline: Date? { session?.deadline }
    var selectedProfile: AwakeProfile? { session?.profile }
    var displayIsKept: Bool { session?.profile?.keepsDisplay ?? display }

    func start(profile: AwakeProfile) {
        let now = Date()
        begin(.init(deadline: now.addingTimeInterval(profile.maxHours * 3600), appID: nil,
                    title: profile.rawValue, profile: profile,
                    downloadGrace: profile == .downloads ? now.addingTimeInterval(60) : nil))
    }


    @discardableResult func start(minutes: Int) -> Bool {
        guard (0...10080).contains(minutes) else { return false }
        return start(until: minutes == 0 ? nil : Date().addingTimeInterval(Double(minutes) * 60))
    }

    @discardableResult func start(until date: Date?) -> Bool {
        guard date.map({ $0 > Date() && $0.timeIntervalSinceNow <= 7 * 86400 }) ?? true else {
            message = "Elige una hora futura, dentro de los próximos 7 días."
            return false
        }
        return begin(.init(deadline: date, appID: nil, title: date == nil ? "Hasta que lo desactives" : "Sesión programada"))
    }

    func start(appID: String, name: String) {
        guard applicationRunning(appID) else { message = "La aplicación ya no está abierta."; return }
        begin(.init(deadline: nil, appID: appID, title: "Mientras esté abierta: \(name)"))
    }

    func stop(_ reason: String = "Sesión detenida.", pauseRules: Bool = true, sound: Bool = false) {
        let wasActive = active
        assertions.release()
        session = nil
        message = reason
        if pauseRules { suppressed = true }
        if wasActive && sound && endSound { NSSound(named: "Glass")?.play() }
        adjustTimer()
    }

    @discardableResult private func begin(_ requested: Session) -> Bool {
        guard permitsPower(for: requested.profile) else { message = "El límite de batería o cargador impide iniciar la sesión."; return false }
        guard assertions.apply(display: requested.profile?.keepsDisplay ?? display) else {
            if !lastRunError { message = "macOS no pudo activar la protección contra reposo." }
            lastRunError = true
            return false
        }
        lastRunError = false
        session = requested
        message = ""
        adjustTimer()
        return true
    }

    private var powerPermits: Bool { permitsPower(for: nil) }

    private func permitsPower(for profile: AwakeProfile?) -> Bool {
        let power = machinePower()
        if let profile {
            return profile.acceptsPower(external: power.external, percent: power.percent,
                                        globalAC: onlyOnPower, globalFloor: floor)
        }
        if power.external { return true }
        if onlyOnPower { return false }
        return !(power.percent.map { floor > 0 && $0 <= floor } ?? false)
    }

    private func applicationRunning(_ id: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    fileprivate func pickRule(_ next: AwakeRule, target: String = "") {
        if session?.automatic == true { stop("", pauseRules: false) }
        cpuTicks = nil
        cpuMatch = false
        rule = next
        ruleTarget = target
        suppressed = false
        lastRunError = false
        persist()
        recheck()
    }

    fileprivate var selection: AwakeRule { rule }
    fileprivate var target: String { ruleTarget }
    fileprivate var paused: Bool { suppressed && rule != .off }

    fileprivate func resumeRules() {
        suppressed = false
        recheck()
    }

    func pickDrive(_ path: URL) {
        stopDrive()
        drivePath = path.path
        driveStatus = "Comprobando disco…"
        pulseDrive(path)
        let next = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pulseDrive(path) }
        }
        next.tolerance = 4
        RunLoop.main.add(next, forMode: .common)
        driveTimer = next
        adjustTimer()
    }

    func stopDrive() {
        driveTimer?.invalidate()
        driveTimer = nil
        drivePath = ""
        driveStatus = ""
        adjustTimer()
    }

    private func pulseDrive(_ path: URL) {
        guard drivePath == path.path else { return }
        guard powerPermits else { stopDrive(); driveStatus = "Disco protegido: límite de batería."; return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok = AwakeConditions.touchExternalDrive(path)
            Task { @MainActor in
                guard let self, self.drivePath == path.path else { return }
                if ok { self.driveStatus = "Lectura del disco correcta · cada 60 s" }
                else { self.stopDrive(); self.driveStatus = "No se pudo leer el archivo de un disco externo local." }
            }
        }
    }

    private func matchesAutomation() -> Bool {
        switch rule {
        case .off: return false
        case .power: return machinePower().external
        case .screen:
            return NSScreen.screens.contains { screen in
                guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
                return CGDisplayIsBuiltin(n.uint32Value) == 0
            }
        case .application: return !ruleTarget.isEmpty && applicationRunning(ruleTarget)
        case .volume:
            return !ruleTarget.isEmpty && FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: [], options: [.skipHiddenVolumes])?
                .contains(where: { $0.standardizedFileURL.path == ruleTarget }) == true
        case .schedule:
            let h = Calendar.current.component(.hour, from: Date())
            if from == to { return false }
            return from < to ? h >= from && h < to : h >= from || h < to
        case .idle: return AwakeConditions.idleSeconds() >= (Int(ruleTarget) ?? 300)
        case .dns: return AwakeConditions.dnsServers().contains(ruleTarget.lowercased())
        case .address: return AwakeConditions.addresses().contains(ruleTarget.lowercased())
        case .usb: return AwakeConditions.usbDevices().contains(ruleTarget)
        case .audio: return AwakeConditions.audioOutput() == ruleTarget
        case .cpu:
            guard let current = AwakeConditions.cpuTicks() else { return false }
            guard let previous = cpuTicks, current.all > previous.all, current.busy >= previous.busy
            else { cpuTicks = current; return false }
            let delta = current.all - previous.all
            // Multiple wake/UI notifications can arrive within the same sample.
            guard delta >= 100 else { return cpuMatch }
            cpuTicks = current
            let percent = 100 * Double(current.busy - previous.busy) / Double(delta)
            cpuMatch = percent >= Double(Int(ruleTarget) ?? 30)
            return cpuMatch
        case .download: return Self.hasActiveDownloads()
        }
    }

    private static func hasActiveDownloads() -> Bool {
            guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return false }
            return (try? FileManager.default.contentsOfDirectory(at: downloads,
                includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]))?
                .contains { file in
                    guard ["download", "crdownload", "part"].contains(file.pathExtension.lowercased()),
                          let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    else { return false }
                    return Date().timeIntervalSince(date) < 180
                } == true
    }

    private func persist() {
        defaults.set(display, forKey: "awake.display")
        defaults.set(floor, forKey: "awake.floor")
        defaults.set(onlyOnPower, forKey: "awake.acOnly")
        defaults.set(endSound, forKey: "awake.sound")
        defaults.set(rule.rawValue, forKey: "awake.rule")
        defaults.set(ruleTarget, forKey: "awake.target")
        defaults.set(from, forKey: "awake.from")
        defaults.set(to, forKey: "awake.to")
    }

    func recheck() {
        guard !skipRefresh else { return }
        skipRefresh = true
        defer { skipRefresh = false; adjustTimer() }
        if !drivePath.isEmpty && !powerPermits { stopDrive(); driveStatus = "Disco protegido: límite de batería." }
        let matches = matchesAutomation()
        if !matches { suppressed = false }
        if let current = session {
            if !permitsPower(for: current.profile) {
                let reason = current.profile == .server || onlyOnPower
                    ? "Sesión terminada: se ha desconectado el cargador."
                    : "Sesión terminada para proteger la batería."
                stop(reason, pauseRules: current.profile != nil, sound: true)
                return
            }
            if current.deadline.map({ $0 <= Date() }) == true {
                stop("Ha terminado el temporizador.", pauseRules: current.profile != nil, sound: true)
            } else if let grace = current.downloadGrace, Date() >= grace, !Self.hasActiveDownloads() {
                stop("Ya no se detectan descargas activas.", pauseRules: true, sound: true)
            } else if let id = current.appID, !applicationRunning(id) {
                stop("Se ha cerrado la aplicación.", pauseRules: false, sound: true)
            } else if current.automatic && (!matches || suppressed) {
                stop("Ya no se cumple la regla.", pauseRules: false, sound: true)
            } else if !assertions.apply(display: current.profile?.keepsDisplay ?? display) {
                stop("macOS no pudo actualizar la protección contra reposo.", pauseRules: true)
            }
        }
        if session == nil && matches && !suppressed {
            begin(.init(deadline: nil, appID: nil, title: "Regla: \(rule.rawValue)", automatic: true))
        }
    }

    private func adjustTimer() {
        let interval: TimeInterval? = {
            if let deadline { return max(0.1, min(5, deadline.timeIntervalSinceNow)) }
            if active || !drivePath.isEmpty || rule == .download || rule == .cpu { return 5 }
            if rule != .off { return 15 }
            return nil
        }()
        guard let interval else { ticker?.invalidate(); ticker = nil; return }
        if let ticker, abs(ticker.timeInterval - interval) < 0.05, ticker.isValid { return }
        ticker?.invalidate()
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.recheck() }
        }
        next.tolerance = min(1, interval * 0.1)
        RunLoop.main.add(next, forMode: .common)
        ticker = next
    }
}

@available(macOS 13.0, *)
@MainActor struct AwakePane: View {
    @ObservedObject var model: AwakeController
    @State private var advanced = false
    @State private var shortcut = AwakeCommands.shared.hasShortcut
    @State private var shortcutError = false
    @State private var custom = false
    @State private var until = Date().addingTimeInterval(3600)

    private var apps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.localizedName != nil }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 9) {
                    Image(systemName: model.active ? "bolt.circle.fill" : "moon.zzz")
                        .foregroundStyle(model.active ? Color.orange : Color.secondary).font(.system(size: 17))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.selectedProfile.map { "Mac despierto · \($0.rawValue)" } ?? (model.active ? "Mac despierto" : "Reposo normal")).font(.system(size: 12, weight: .semibold))
                        if model.active {
                            if let date = model.deadline {
                                Text(date, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                            } else {
                                Text(model.title).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    if model.active { Button("Detener") { model.stop() }.accessibilityIdentifier("awake-stop") }
                }
                .padding(9).background(.primary.opacity(0.052), in: RoundedRectangle(cornerRadius: 8))
                if !model.message.isEmpty {
                    Text(model.message).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: 5) {
                    ForEach(AwakeProfile.allCases) { profile in
                        Button(profile.rawValue) { model.start(profile: profile) }
                            .help(profile.summary)
                            .accessibilityHint(profile.summary)
                            .accessibilityAddTraits(model.selectedProfile == profile ? .isSelected : [])
                    }
                }.buttonStyle(.bordered)
                if let profile = model.selectedProfile {
                    Text(profile.summary).foregroundStyle(.secondary)
                }
                HStack(spacing: 5) {
                    Button("15 min") { model.start(minutes: 15) }.accessibilityIdentifier("awake-15")
                    Button("1 hora") { model.start(minutes: 60) }
                    Button("2 horas") { model.start(minutes: 120) }
                    Button("Indefinido") { model.start(minutes: 0) }
                }.buttonStyle(.bordered)
                HStack {
                    Button(custom ? "Ocultar hora" : "Hasta una hora…") { custom.toggle() }
                    Menu("Mientras use…") {
                        ForEach(apps, id: \.processIdentifier) { app in
                            if let id = app.bundleIdentifier, let name = app.localizedName {
                                Button(name) { model.start(appID: id, name: name) }
                            }
                        }
                    }
                }
                if custom {
                    HStack {
                        DatePicker("Fin", selection: $until, displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                        Button("Iniciar") { model.start(until: until); if model.active { custom = false } }
                    }
                }
                Divider()
                Toggle("Mantener también la pantalla encendida", isOn: Binding(
                    get: { model.displayIsKept }, set: { model.display = $0 }))
                    .toggleStyle(.switch).disabled(model.selectedProfile != nil)
                DisclosureGroup("Reglas y batería", isExpanded: $advanced) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Solo con el cargador conectado", isOn: $model.onlyOnPower)
                        Picker("Parar con batería al", selection: $model.floor) {
                            Text("Sin límite").tag(0)
                            ForEach([10,20,30,40,50], id: \.self) { Text("\($0) %").tag($0) }
                        }.disabled(model.onlyOnPower)
                        Toggle("Aviso sonoro al terminar", isOn: $model.endSound)
                        Toggle("⌘⌥⇧K: 1 hora o detener", isOn: Binding(
                            get: { shortcut }, set: { enabled in
                                shortcutError = !AwakeCommands.shared.setShortcut(enabled)
                                shortcut = AwakeCommands.shared.hasShortcut
                            }))
                        if shortcutError { Text("Atajo no disponible.").foregroundStyle(.secondary) }
                        Menu("Regla: \(model.selection.rawValue)") {
                            ForEach(AwakeRule.allCases) { rule in
                                switch rule {
                                case .application:
                                    Menu(rule.rawValue) {
                                        ForEach(apps, id: \.processIdentifier) { app in
                                            if let id = app.bundleIdentifier, let name = app.localizedName {
                                                Button(name) { model.pickRule(rule, target: id) }
                                            }
                                        }
                                    }
                                case .volume:
                                    Menu(rule.rawValue) {
                                        let volumes = FileManager.default.mountedVolumeURLs(
                                            includingResourceValuesForKeys: [.volumeLocalizedNameKey], options: [.skipHiddenVolumes])?
                                            .filter { $0.path != "/" } ?? []
                                        if volumes.isEmpty { Text("No hay discos externos montados") }
                                        ForEach(volumes, id: \.path) { url in
                                            Button(url.lastPathComponent) { model.pickRule(rule, target: url.standardizedFileURL.path) }
                                        }
                                    }
                                case .idle:
                                    Menu(rule.rawValue) {
                                        ForEach([1, 5, 15, 30], id: \.self) { minutes in
                                            Button("\(minutes) minutos") { model.pickRule(rule, target: String(minutes * 60)) }
                                        }
                                    }
                                case .cpu:
                                    Menu(rule.rawValue) {
                                        ForEach([10, 25, 50, 75], id: \.self) { percent in
                                            Button("Desde \(percent) %") { model.pickRule(rule, target: String(percent)) }
                                        }
                                    }
                                case .dns, .address, .usb, .audio:
                                    Menu(rule.rawValue) {
                                        let values = {
                                            switch rule {
                                            case .dns: return AwakeConditions.dnsServers().sorted()
                                            case .address: return AwakeConditions.addresses().sorted()
                                            case .usb: return AwakeConditions.usbDevices().sorted()
                                            case .audio: return AwakeConditions.audioOutput().map { [$0] } ?? []
                                            default: return []
                                            }
                                        }()
                                        if values.isEmpty { Text("No detectado") }
                                        ForEach(values, id: \.self) { value in
                                            Button(value) { model.pickRule(rule, target: value) }
                                        }
                                    }
                                default: Button(rule.rawValue) { model.pickRule(rule) }
                                }
                            }
                        }
                        if !model.target.isEmpty {
                            let text = model.selection == .idle ? "\((Int(model.target) ?? 300) / 60) min"
                                : model.selection == .cpu ? "\(model.target) %" : model.target
                            Text(text).lineLimit(1).foregroundStyle(.secondary)
                        }
                        if model.selection == .schedule {
                            HStack {
                                Picker("Desde", selection: $model.from) { ForEach(0..<24) { Text(String(format: "%02d:00",$0)).tag($0) } }
                                Picker("Hasta", selection: $model.to) { ForEach(0..<24) { Text(String(format: "%02d:00",$0)).tag($0) } }
                            }
                            if model.from == model.to { Text("Elige dos horas distintas.").foregroundStyle(.secondary) }
                        }
                        if model.selection == .download { Text("Vigila archivos .download, .crdownload y .part recientes en Descargas.").foregroundStyle(.secondary) }
                        if model.paused { Button("Reanudar regla automática") { model.resumeRules() } }
                    }.padding(.top, 6)
                }
                DisclosureGroup("Mantener disco externo activo") {
                    VStack(alignment: .leading, spacing: 5) {
                        if !model.drivePath.isEmpty {
                            Button("Detener lectura del disco") { model.stopDrive() }
                        } else {
                            Button("Elegir un archivo del disco…") {
                                let owner = model
                                let panel = NSOpenPanel()
                                NSApp.activate(ignoringOtherApps: true)
                                panel.title = "Elegir archivo de un disco externo"
                                panel.message = "Solo se leerá un byte. No se modificará el archivo."
                                panel.canChooseDirectories = false
                                panel.canChooseFiles = true
                                panel.resolvesAliases = true
                                panel.begin { response in
                                    if response == .OK, let url = panel.url { owner.pickDrive(url) }
                                }
                            }
                        }
                        if !model.driveStatus.isEmpty { Text(model.driveStatus).foregroundStyle(.secondary) }
                        Text("Lee un byte cada minuto. No modifica el archivo ni inicia al abrir la app.")
                            .foregroundStyle(.secondary)
                    }.padding(.top, 5)
                }
                Text("Con la tapa cerrada, iNexoTools no sustituye el modo de pantalla cerrada de macOS.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11))
            .padding(.trailing, 2)
        }
        .onAppear { model.recheck() }
    }
}

@available(macOS 13.0, *)
@MainActor func awakeSmokeTest() {
    // Only used via the explicit local QA argument. It never saves preferences.
    let probe = AwakeAssertions()
    guard probe.apply(display: false) else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { probe.release() }
}
