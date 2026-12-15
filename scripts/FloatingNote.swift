import AppKit

@_cdecl("inexo_note_open")
public func inexoNoteOpen() {
    DispatchQueue.main.async { FloatingNote.shared.open() }
}

@_cdecl("inexo_note_close")
public func inexoNoteClose() {
    DispatchQueue.main.async { FloatingNote.shared.close() }
}

private final class NotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class NoteTextView: NSTextView {
    override var needsPanelToBecomeKey: Bool { true }
}

@MainActor private final class FloatingNote: NSObject, NSTextViewDelegate, NSWindowDelegate {
    static let shared = FloatingNote()
    private static let key = "iNexoTools.floatingNote"
    private var panel: NotePanel?
    private weak var editor: NSTextView?
    private var persistence: DispatchWorkItem?

    func open() {
        if let panel { panel.orderFrontRegardless(); return }
        let window = NotePanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                               styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        window.title = "Nota flotante"
        window.level = .floating
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentMinSize = NSSize(width: 220, height: 110)
        window.delegate = self
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 240))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let text = NoteTextView(frame: scroll.contentView.bounds)
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.font = NSFont.systemFont(ofSize: 14)
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        text.string = Self.savedBody()
        text.setAccessibilityLabel("Contenido de la nota flotante")
        text.delegate = self
        scroll.documentView = text
        window.contentView = scroll
        editor = text
        panel = window
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: max(frame.minX, frame.maxX - window.frame.width - 22),
                                                y: frame.maxY - 16))
        } else {
            window.center()
        }
        // Display without activating the utility or interrupting the active app.
        // Clicking the text view makes just this nonactivating panel key.
        window.orderFrontRegardless()
    }

    func close() { panel?.close() }

    func textDidChange(_ notification: Notification) {
        persistence?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        persistence = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300), execute: work)
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === panel else { return }
        persistence?.cancel()
        persistence = nil
        save()
        panel = nil
        editor = nil
    }

    private static func savedBody() -> String {
        UserDefaults.standard.string(forKey: key) ?? ""
    }

    private func save() {
        if let editor { UserDefaults.standard.set(editor.string, forKey: Self.key) }
    }
}
