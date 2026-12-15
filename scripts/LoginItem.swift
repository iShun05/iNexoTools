import ServiceManagement
import OSLog

@_cdecl("inexo_login_item")
public func inexoLoginItem(_ request: Int32) -> Int32 {
    guard #available(macOS 13.0, *) else { return -1 }
    let item = SMAppService.mainApp
    do {
        if request == 1 && (item.status == .notRegistered || item.status == .notFound) { try item.register() }
        if request == 0 && (item.status == .enabled || item.status == .requiresApproval) {
            try item.unregister()
        }
        if request == 2 { SMAppService.openSystemSettingsLoginItems() }
    } catch {
        Logger(subsystem: "dev.inexo.screenshot", category: "LoginItem")
            .error("No se pudo actualizar el inicio de sesión")
        return -2
    }
    let status: Int32
    switch item.status {
    case .enabled: status = 1
    case .requiresApproval: status = 2
    case .notRegistered: status = 0
    default: status = -1
    }
    Logger(subsystem: "dev.inexo.screenshot", category: "LoginItem")
        .notice("LoginItem status: \(status, privacy: .public)")
    return status
}
