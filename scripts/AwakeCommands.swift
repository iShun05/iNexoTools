import AppKit
import Carbon

@available(macOS 13.0, *)
@MainActor final class AwakeCommands: NSObject {
    static let shared = AwakeCommands()
    private var handler: EventHandlerRef?
    private var shortcut: EventHotKeyRef?
    private let defaults = UserDefaults.standard

    func install() {
        let manager = NSAppleEventManager.shared()
        manager.setEventHandler(self, andSelector: #selector(start(_:reply:)),
                                forEventClass: 0x494e4157, andEventID: 0x73747274)
        manager.setEventHandler(self, andSelector: #selector(stop(_:reply:)),
                                forEventClass: 0x494e4157, andEventID: 0x73746f70)
        manager.setEventHandler(self, andSelector: #selector(status(_:reply:)),
                                forEventClass: 0x494e4157, andEventID: 0x73746174)
        if defaults.bool(forKey: "awake.shortcut") { _ = setShortcut(true) }
    }

    var hasShortcut: Bool { shortcut != nil }

    func setShortcut(_ enabled: Bool) -> Bool {
        if enabled && shortcut == nil {
            if handler == nil {
                var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
                let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                    guard let event else { return OSStatus(eventNotHandledErr) }
                    var key = EventHotKeyID()
                    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size,
                        nil, &key)
                    guard result == noErr, key.signature == 0x494e4157, key.id == 1
                    else { return OSStatus(eventNotHandledErr) }
                    Task { @MainActor in
                        let model = AwakeController.shared
                        if model.active { model.stop() } else { model.start(minutes: 60) }
                    }
                    return noErr
                }, 1, &type, nil, &handler)
                guard result == noErr else { return false }
            }
            let result = RegisterEventHotKey(UInt32(kVK_ANSI_K),
                UInt32(cmdKey | optionKey | shiftKey),
                EventHotKeyID(signature: 0x494e4157, id: 1), GetApplicationEventTarget(),
                0, &shortcut)
            guard result == noErr else { shortcut = nil; return false }
        } else if !enabled, let shortcut {
            UnregisterEventHotKey(shortcut)
            self.shortcut = nil
        }
        defaults.set(enabled, forKey: "awake.shortcut")
        return true
    }

    private func answer(_ reply: NSAppleEventDescriptor, _ value: Bool) {
        reply.setParam(NSAppleEventDescriptor(boolean: value), forKeyword: AEKeyword(keyDirectObject))
    }

    @objc private func start(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        let count = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.int32Value ?? 60
        guard count >= 0 && count <= 10080 else { answer(reply, false); return }
        answer(reply, AwakeController.shared.start(minutes: Int(count)))
    }

    @objc private func stop(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        AwakeController.shared.stop()
        answer(reply, true)
    }

    @objc private func status(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        answer(reply, AwakeController.shared.active)
    }
}
