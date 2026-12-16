import AppKit
import Darwin
import SwiftUI

struct InexoProcess: Identifiable {
    let pid: Int32
    let uid: UInt32
    let cpu: Double
    let resident: UInt64
    let state: String
    let name: String
    var id: Int32 { pid }
}

// Match the start timestamp as well as PID and both user IDs before any signal.
struct InexoProcessIdentity: Equatable {
    let pid: Int32
    let uid: UInt32
    let realUID: UInt32
    let started: UInt64
    let micros: UInt64
    let path: String

    static func lookup(_ pid: Int32) -> Self? {
        guard pid > 1 else { return nil }
        var stats = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &stats, size) == size else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let name = String(cString: path)
        guard name.hasPrefix("/") else { return nil }
        return Self(pid: pid, uid: stats.pbi_uid, realUID: stats.pbi_ruid,
            started: stats.pbi_start_tvsec, micros: stats.pbi_start_tvusec,
            path: URL(fileURLWithPath: name).resolvingSymlinksInPath().path)
    }

    var permitsSignal: Bool {
        let own = geteuid()
        let path = self.path.lowercased()
        let protected = ["/system/", "/usr/libexec/", "/sbin/", "/usr/sbin/"]
        return own != 0 && uid == own && realUID == own && pid > 1
            && pid != getpid() && pid != getppid()
            && !protected.contains(where: { path.hasPrefix($0) })
    }

    enum Result { case sent, noLongerExists, protected, failed }

    // Only the explicit choice in the table can reach this. No group signals or sudo.
    @MainActor func end(force: Bool) -> Result {
        guard permitsSignal else { return .protected }
        guard let current = Self.lookup(pid), current == self else { return .noLongerExists }
        guard current.permitsSignal else { return .protected }
        if !force, let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != nil,
           app.activationPolicy == .regular {
            return app.terminate() ? .sent : .failed
        }
        let result = Darwin.kill(pid, force ? SIGKILL : SIGTERM)
        if result == 0 { return .sent }
        return errno == ESRCH ? .noLongerExists : .failed
    }
}

struct InexoProcessSnapshot {
    let processes: [InexoProcess]
    let ticks: (busy: UInt64, all: UInt64)?
    let memory: (used: UInt64, total: UInt64)?
    let swap: UInt64?
    let disk: UInt64?
    let thermal: String

    static func parse(_ raw: String) -> [InexoProcess] {
        raw.split(separator: "\n").compactMap { line in
            let values = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard values.count == 6, let pid = Int32(values[0]), pid > 0,
                  let uid = UInt32(values[1]), let cpu = Double(values[2]), cpu.isFinite, cpu >= 0,
                  let kb = UInt64(values[3]), kb <= UInt64.max / 1024 else { return nil }
            let name = values[5].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let short = name.hasPrefix("/") ? URL(fileURLWithPath: name).lastPathComponent : name
            return InexoProcess(pid: pid, uid: uid, cpu: cpu,
                resident: kb * 1024, state: String(values[4]), name: short)
        }
    }

    static func collect() -> Self? {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-A", "-o", "pid=,uid=,pcpu=,rss=,state=,comm="]
        task.environment = ["LC_ALL": "C"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let raw = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0, raw.count < 8 * 1024 * 1024 else { return nil }
        let rows = parse(String(decoding: raw, as: UTF8.self))
        guard !rows.isEmpty else { return nil }
        let disk = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber)?.uint64Value
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Normal"
        case .fair: thermal = "Elevada"
        case .serious: thermal = "Alta"
        case .critical: thermal = "Crítica"
        @unknown default: thermal = "—"
        }
        return Self(processes: rows, ticks: AwakeConditions.cpuTicks(), memory: ram(),
                    swap: swapUsed(), disk: disk, thermal: thermal)
    }

    private static func ram() -> (UInt64, UInt64)? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        let capacity = MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        var page: vm_size_t = 0
        guard host_page_size(host, &page) == KERN_SUCCESS, page > 0 else { return nil }
        let result = withUnsafeMutablePointer(to: &stats) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let nonpurgeable = UInt64(stats.internal_page_count) > UInt64(stats.purgeable_count)
            ? UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count) : 0
        let usedPages = nonpurgeable + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        let total = ProcessInfo.processInfo.physicalMemory
        return (min(usedPages * UInt64(page), total), total)
    }

    private static func swapUsed() -> UInt64? {
        var info = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &info, &size, nil, 0) == 0 else { return nil }
        return info.xsu_used
    }
}

@available(macOS 13.0, *)
@MainActor struct ProcessesPane: View {
    private enum Sort: String, CaseIterable {
        case cpu = "CPU", memory = "RAM", name = "Nombre", pid = "PID"
    }
    private struct Selected {
        let row: InexoProcess
        let identity: InexoProcessIdentity?
    }
    private struct Pending {
        let selected: Selected
        let force: Bool
    }

    @State private var data: InexoProcessSnapshot?
    @State private var previousTicks: (busy: UInt64, all: UInt64)?
    @State private var load: Double?
    @State private var query = ""
    @State private var sort: Sort = .cpu
    @State private var all = false
    @State private var paused = false
    @State private var loading = false
    @State private var selection: Selected?
    @State private var pending: Pending?
    @State private var info = ""
    private let userID = geteuid()

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                metric("CPU", load.map { String(format: "%.0f %%", $0) } ?? "—")
                metric("RAM aprox.", data?.memory.map { bytes($0.used) + " / " + bytes($0.total) } ?? "—")
                metric("Intercambio", data?.swap.map { bytes($0) } ?? "—")
            }
            HStack(spacing: 6) {
                Label(data?.disk.map { bytes($0) + " libres" } ?? "Disco —", systemImage: "internaldrive")
                Spacer()
                Label(data?.thermal ?? "—", systemImage: "thermometer")
                Button { paused.toggle() } label: { Image(systemName: paused ? "play.circle" : "pause.circle") }
                    .buttonStyle(.plain)
                    .help(paused ? "Reanudar actualización" : "Pausar actualización")
                    .accessibilityLabel(paused ? "Reanudar actualización" : "Pausar actualización")
                Button { Task { await refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .disabled(loading)
                    .accessibilityLabel("Actualizar métricas")
            }
            .foregroundStyle(.secondary)
            .font(.system(size: 10))
            HStack(spacing: 5) {
                TextField("Buscar por nombre o PID", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("process-search")
                Menu(all ? "Todos" : "Mis procesos") {
                    Button("Mis procesos") { all = false }
                    Button("Todos los procesos") { all = true }
                }.fixedSize()
                Menu(sort.rawValue) {
                    ForEach(Sort.allCases, id: \.self) { item in Button(item.rawValue) { sort = item } }
                }.fixedSize()
                .accessibilityLabel("Ordenar por \(sort.rawValue)")
            }
            HStack(spacing: 5) {
                Text("PROCESO").frame(maxWidth: .infinity, alignment: .leading)
                Text("PID").frame(width: 46, alignment: .trailing)
                Text("CPU").frame(width: 52, alignment: .trailing)
                Text("RAM").frame(width: 63, alignment: .trailing)
            }.padding(.horizontal, 6)
            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(visible) { row in
                        Button {
                            selection = .init(row: row, identity: InexoProcessIdentity.lookup(row.pid))
                            pending = nil
                            info = ""
                        } label: {
                            HStack(spacing: 5) {
                                Text(row.name).lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(row.pid)").frame(width: 46, alignment: .trailing)
                                Text(String(format: "%.1f %%", row.cpu)).frame(width: 52, alignment: .trailing)
                                Text(bytes(row.resident)).frame(width: 63, alignment: .trailing)
                            }
                            .monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .background(.primary.opacity(selection?.row.pid == row.pid ? 0.13 : 0.035),
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("process-\(row.pid)")
                        .help("\(row.name) · PID \(row.pid) · Estado \(row.state)")
                    }
                    if visible.isEmpty {
                        Text(data == nil ? "Cargando procesos…" : "No se encontraron procesos.")
                            .foregroundStyle(.secondary).padding(8)
                    }
                }
            }
            .accessibilityIdentifier("process-list")
            .frame(maxHeight: .infinity)
            Divider()
            if let pending {
                Text(pending.force ? "Forzar \(pending.selected.row.name) (PID \(pending.selected.row.pid)) puede perder cambios."
                                   : "¿Finalizar \(pending.selected.row.name) (PID \(pending.selected.row.pid))?")
                    .font(.system(size: 10)).lineLimit(2)
                HStack {
                    Button("Cancelar") { self.pending = nil }
                    Spacer()
                    Button(pending.force ? "Forzar salida" : "Finalizar") { commit(pending) }
                        .tint(pending.force ? .red : nil)
                        .accessibilityIdentifier("process-confirm")
                }
            } else {
                HStack(spacing: 6) {
                    let allowed = selection?.identity?.permitsSignal == true
                    Text(footer)
                        .foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 3)
                    Button("Finalizar") { prepare(false) }
                        .disabled(!allowed).accessibilityIdentifier("process-finish")
                    Button("Forzar…") { prepare(true) }
                        .disabled(!allowed).accessibilityIdentifier("process-force")
                }
            }
        }
        .font(.system(size: 11))
        .task {
            while !Task.isCancelled {
                if !paused || data == nil { await refresh() }
                try? await Task.sleep(nanoseconds: paused ? 700_000_000 : 2_000_000_000)
            }
        }
    }

    private var footer: String {
        if !info.isEmpty { return info }
        guard let selection else { return paused ? "En pausa · \(visible.count) procesos" : "\(visible.count) procesos" }
        guard selection.identity?.permitsSignal == true else { return "Solo lectura · PID \(selection.row.pid)" }
        return "\(selection.row.name) · PID \(selection.row.pid)"
    }

    private var visible: [InexoProcess] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (data?.processes ?? []).filter {
            (all || $0.uid == userID) && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle)
                                         || String($0.pid).contains(needle))
        }.sorted { l, r in
            switch sort {
            case .cpu: return l.cpu == r.cpu ? l.pid < r.pid : l.cpu > r.cpu
            case .memory: return l.resident == r.resident ? l.pid < r.pid : l.resident > r.resident
            case .name:
                let cmp = l.name.localizedStandardCompare(r.name)
                return cmp == .orderedSame ? l.pid < r.pid : cmp == .orderedAscending
            case .pid: return l.pid < r.pid
            }
        }
    }

    private func metric(_ name: String, _ reading: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 9)).foregroundStyle(.secondary)
            Text(reading).font(.system(size: 12, weight: .semibold)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading)
         .padding(.horizontal, 7).padding(.vertical, 6)
         .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func bytes(_ value: UInt64) -> String {
        let scale = Double(value)
        if value >= 1_073_741_824 { return String(format: "%.1f GB", scale / 1_073_741_824) }
        return String(format: "%.0f MB", scale / 1_048_576)
    }

    private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let measurement = await Task.detached(priority: .utility) { InexoProcessSnapshot.collect() }.value
        guard !Task.isCancelled else { return }
        if let m = measurement {
            if let a = previousTicks, let b = m.ticks, b.all > a.all, b.busy >= a.busy {
                load = min(100, max(0, Double(b.busy - a.busy) * 100 / Double(b.all - a.all)))
            }
            previousTicks = m.ticks
            data = m
        } else {
            info = "No se pudieron leer los procesos."
        }
    }

    private func prepare(_ force: Bool) {
        guard let selected = selection, selected.identity?.permitsSignal == true else { return }
        pending = Pending(selected: selected, force: force)
    }

    private func commit(_ action: Pending) {
        pending = nil
        guard let identity = action.selected.identity else { return }
        switch identity.end(force: action.force) {
        case .sent:
            info = "Orden enviada a PID \(identity.pid)."
            selection = nil
            Task { await refresh() }
        case .noLongerExists: info = "Ese proceso ya no es el mismo."; selection = nil
        case .protected: info = "El proceso está protegido."
        case .failed: info = "macOS no pudo cerrarlo."
        }
    }
}
