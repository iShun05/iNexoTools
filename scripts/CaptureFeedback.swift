import AppKit

// kind 0: empieza una selección. kind 1: captura hecha.
@_cdecl("inexo_feedback")
public func inexoFeedback(_ kind: Int32) {
    DispatchQueue.main.async { CaptureFeedback.show(captured: kind != 0) }
}

@MainActor private enum CaptureFeedback {
    private static var windows: [NSWindow] = []
    private static let sounds = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"

    static func show(captured: Bool) {
        let sound = captured
            ? NSSound(contentsOfFile: sounds + "Screen Capture.aif", byReference: true) ?? NSSound(named: "Grab")
            : NSSound(named: "Tink")
        sound?.play()

        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let frame = captured ? screen.frame : NSRect(x: point.x - 44, y: point.y - 44, width: 88, height: 88)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.sharingType = .none // que no salga en la propia captura
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        window.contentView = view
        guard let layer = view.layer else { return }

        if captured {
            // Destello blanco breve, como el obturador.
            layer.backgroundColor = NSColor.white.cgColor
            window.alphaValue = reduce ? 0.12 : 0.4
        } else {
            // Anillo que se expande bajo el cursor al empezar a seleccionar.
            let ring = CAShapeLayer()
            ring.frame = view.bounds
            ring.path = CGPath(ellipseIn: view.bounds.insetBy(dx: 6, dy: 6), transform: nil)
            ring.fillColor = NSColor.white.withAlphaComponent(0.12).cgColor
            ring.strokeColor = NSColor.white.cgColor
            ring.lineWidth = 2
            ring.shadowColor = NSColor.black.cgColor
            ring.shadowOpacity = 0.6
            ring.shadowRadius = 3
            ring.shadowOffset = .zero
            layer.addSublayer(ring)
            if !reduce {
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.25
                grow.toValue = 1
                grow.duration = 0.3
                grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                ring.add(grow, forKey: "grow")
            }
        }

        windows.append(window)
        window.orderFrontRegardless()
        let duration = captured ? 0.35 : 0.5
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) {
            window.orderOut(nil)
            windows.removeAll { $0 === window }
        }
    }
}
