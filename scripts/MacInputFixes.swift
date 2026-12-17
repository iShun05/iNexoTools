import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Optional, in-process input adjustments. Enabling neither feature installs a tap.
/// The active tap never logs, stores, or transmits key events.
@MainActor
final class MacInputFixes {
    static let shared = MacInputFixes()
    private static let finder = "com.apple.finder"
    private static let companion = "com.apotenza.SimpleMacFixes"
    private static let remappedEvent: Int64 = 0x494e45584f464958

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var finderCut = false
    private var mouseWheel = false
    private var cutGeneration: UInt64 = 0
    private var pendingCut: FileCut?

    private struct FileCut {
        let finderPID: pid_t
        let clipboardVersion: Int
    }

    private init() {}

    /// Return false without prompting if Accessibility is unavailable or the
    /// upstream app is already managing the same global input.
    @discardableResult
    func set(finderCut: Bool, mouseWheel: Bool) -> Bool {
        guard finderCut || mouseWheel else {
            stop()
            return true
        }
        guard AXIsProcessTrusted(),
              NSRunningApplication.runningApplications(withBundleIdentifier: Self.companion).isEmpty
        else {
            stop()
            return false
        }

        if let tap, CGEvent.tapIsEnabled(tap: tap),
           finderCut == self.finderCut, mouseWheel == self.mouseWheel { return true }

        var mask: CGEventMask = 0
        if finderCut { mask |= 1 << CGEventType.keyDown.rawValue }
        if mouseWheel { mask |= 1 << CGEventType.scrollWheel.rawValue }
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, kind, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let fixes = Unmanaged<MacInputFixes>.fromOpaque(context).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    fixes.handle(kind, event: event) ? Unmanaged.passUnretained(event) : nil
                }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let newSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, newTap, 0)
        else { return false }

        stop()
        self.finderCut = finderCut
        self.mouseWheel = mouseWheel
        tap = newTap
        runLoopSource = newSource
        CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        return true
    }

    private func stop() {
        pendingCut = nil
        cutGeneration &+= 1
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        runLoopSource = nil
        finderCut = false
        mouseWheel = false
    }

    private func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            cutGeneration &+= 1
            pendingCut = nil
            if type == .tapDisabledByTimeout, let tap, AXIsProcessTrusted() {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        case .scrollWheel where mouseWheel:
            Self.rewriteWheel(event)
        case .keyDown where finderCut:
            return handleFinderShortcut(event)
        default:
            break
        }
        return true
    }

    nonisolated static func shouldReverseWheel(phase: Int64, momentum: Int64,
                                                continuous: Bool, natural: Bool) -> Bool {
        // Only discrete wheel events. Some smooth-scroll devices also look like
        // a trackpad; intentionally pass them through instead of guessing.
        natural && phase == 0 && momentum == 0 && !continuous
    }

    private static func rewriteWheel(_ event: CGEvent) {
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        guard phase == 0, momentum == 0, !continuous,
              shouldReverseWheel(phase: phase, momentum: momentum, continuous: continuous,
                                 natural: NSEvent(cgEvent: event)?.isDirectionInvertedFromDevice == true)
        else { return }

        // Quartz re-derives the other deltas on setting the integer delta; read
        // each representation first and then set fixed and point deltas last.
        let axes: [(CGEventField, CGEventField, CGEventField)] = [
            (CGEventField.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1),
            (.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2)
        ]
        for (line, fixed, point) in axes {
            let lineValue = event.getIntegerValueField(line)
            let fixedValue = event.getDoubleValueField(fixed)
            let pointValue = event.getIntegerValueField(point)
            guard lineValue != .min, pointValue != .min else { continue }
            event.setIntegerValueField(line, value: -lineValue)
            event.setDoubleValueField(fixed, value: -fixedValue)
            event.setIntegerValueField(point, value: -pointValue)
        }
    }

    private func handleFinderShortcut(_ event: CGEvent) -> Bool {
        let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        guard modifiers == .maskCommand,
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              event.getIntegerValueField(.eventSourceUserData) != Self.remappedEvent,
              let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == Self.finder
        else { return true }
        let pid = finder.processIdentifier
        let target = event.getIntegerValueField(.eventTargetUnixProcessID)
        guard target == 0 || target == Int64(pid),
              let key = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased(),
              key == "x" || key == "v",
              Self.fileBrowserFocused(pid)
        else { return true }

        let clipboard = NSPasteboard.general
        if key == "x" {
            pendingCut = nil
            cutGeneration &+= 1
            let generation = cutGeneration
            let oldVersion = clipboard.changeCount
            guard let copy = Self.copyKeyCode(),
                  Self.postShortcut(copy, modifiers: .maskCommand, to: pid)
            else { return true }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(90)) { [weak self] in
                guard let self, self.finderCut, self.cutGeneration == generation,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                let current = NSPasteboard.general
                let version = current.changeCount
                // A failed copy, text, or intervening clipboard updates must
                // never be converted into a move.
                guard version == oldVersion + 1,
                      Self.containsOnlyFileURLs(current),
                      current.changeCount == version else { return }
                self.pendingCut = FileCut(finderPID: pid, clipboardVersion: version)
            }
            return false
        }

        // Paste moves only a cut from this Finder instance while the exact
        // file clipboard is still intact. Any other paste is untouched.
        cutGeneration &+= 1
        let cut = pendingCut
        pendingCut = nil
        guard let cut, cut.finderPID == pid, clipboard.changeCount == cut.clipboardVersion,
              Self.containsOnlyFileURLs(clipboard), clipboard.changeCount == cut.clipboardVersion,
              let pasteKey = CGKeyCode(exactly: event.getIntegerValueField(.keyboardEventKeycode))
        else { return true }
        return !Self.postShortcut(pasteKey, modifiers: [.maskCommand, .maskAlternate], to: pid)
    }

    private static func containsOnlyFileURLs(_ clipboard: NSPasteboard) -> Bool {
        guard let items = clipboard.pasteboardItems, !items.isEmpty else { return false }
        return items.allSatisfy { $0.types.contains(.fileURL) }
    }

    private static func postShortcut(_ key: CGKeyCode, modifiers: CGEventFlags, to pid: pid_t) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = modifiers
            event.setIntegerValueField(.eventSourceUserData, value: Self.remappedEvent)
            event.postToPid(pid)
        }
        return true
    }

    private static func fileBrowserFocused(_ pid: pid_t) -> Bool {
        let finder = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(finder, 0.06)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(finder, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        let element = value as! AXUIElement
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let name = role as? String else { return false }
        // Unknown/inline editable roles are not intercepted.
        return ["AXOutline", "AXTable", "AXList", "AXBrowser", "AXScrollArea",
                "AXRow", "AXCell", "AXImage"].contains(name)
    }

    private static func copyKeyCode() -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(data).takeUnretainedValue() as Data
        return layout.withUnsafeBytes { bytes in
            guard let pointer = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code: UInt16 in 0..<128 {
                var dead: UInt32 = 0
                var count = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let result = UCKeyTranslate(pointer, code, UInt16(kUCKeyActionDown), 0,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                            &dead, characters.count, &count, &characters)
                if result == noErr, count == 1, characters[0] == 99 { return CGKeyCode(code) }
            }
            return nil
        }
    }
}
