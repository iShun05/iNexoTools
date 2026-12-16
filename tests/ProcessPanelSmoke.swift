import Foundation
import Darwin

@main struct ProcessPanelSmoke {
    @MainActor static func main() throws {
        let captured = InexoProcessSnapshot.parse("""
           24 501 17.4 2048 S /Applications/Test App.app/Contents/MacOS/Test App
           25 0 0.0 0 R launchd
             malformed
        """)
        precondition(captured.count == 2 && captured[0].name == "Test App")
        precondition(captured[0].resident == 2_097_152 && captured[0].cpu == 17.4)
        guard let actual = InexoProcessSnapshot.collect() else { fatalError("no measurements") }
        precondition(actual.processes.contains(where: { $0.pid == getpid() }))
        precondition(actual.memory.map { $0.total > 0 && $0.total >= $0.used } == true)
        precondition(actual.ticks.map { $0.all > $0.busy } == true)
        precondition(InexoProcessIdentity.lookup(getpid())?.permitsSignal == false)
        precondition(InexoProcessIdentity.lookup(1) == nil)

        func spawned() throws -> Process {
            let item = Process()
            item.executableURL = URL(fileURLWithPath: "/bin/sleep")
            item.arguments = ["30"]
            try item.run()
            return item
        }
        let graceful = try spawned()
        defer { if graceful.isRunning { graceful.terminate() } }
        let id = InexoProcessIdentity.lookup(graceful.processIdentifier)!
        let stale = InexoProcessIdentity(pid: id.pid, uid: id.uid, realUID: id.realUID,
                           started: id.started + 1, micros: id.micros, path: id.path)
        precondition(stale.end(force: true) == .noLongerExists && graceful.isRunning)
        precondition(id.permitsSignal && id.end(force: false) == .sent)
        graceful.waitUntilExit()
        precondition(graceful.terminationStatus == SIGTERM)

        let forced = try spawned()
        defer { if forced.isRunning { forced.terminate() } }
        let forceId = InexoProcessIdentity.lookup(forced.processIdentifier)!
        precondition(forceId.end(force: true) == .sent)
        forced.waitUntilExit()
        precondition(forced.terminationStatus == SIGKILL)
        print("PASS: métricas del Mac, PID obsoleto rechazado y dos procesos sintéticos finalizados.")
    }
}
