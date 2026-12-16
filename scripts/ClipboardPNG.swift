import AppKit
import OSLog

private let clipboardLog = Logger(subsystem: "dev.inexo.screenshot", category: "ClipboardCheck")

private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    private let png: Data
    init(_ png: Data) { self.png = png }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let representation = NSBitmapImageRep(data: png),
              let tiff = representation.representation(using: .tiff, properties: [.compressionMethod: NSNumber(value: NSBitmapImageRep.TIFFCompression.lzw.rawValue)])
        else { return }
        item.setData(tiff, forType: .tiff)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {}
}

func inexoPublishPNG(_ data: Data, to board: NSPasteboard) -> Bool {
    let item = NSPasteboardItem()
    guard item.setData(data, forType: .png) else { return false }
    // Older paste targets only request TIFF. Encode it lazily, never during capture.
    item.setDataProvider(TIFFProvider(data), forTypes: [.tiff])
    board.clearContents()
    return board.writeObjects([item])
}

@_cdecl("inexo_copy_png")
public func inexoCopyPNG(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Int32 {
    writePNG(bytes, count, track: true)
}

func inexoCopyPNGUntracked(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Int32 {
    writePNG(bytes, count, track: false)
}

private func writePNG(_ bytes: UnsafePointer<UInt8>?, _ count: Int, track: Bool) -> Int32 {
    guard let bytes, count >= 24, count <= 64 * 1024 * 1024 else { return 0 }
    let data = Data(bytes: bytes, count: count)
    let write = {
        let board = NSPasteboard.general
        let changed = board.changeCount
        let ok = inexoPublishPNG(data, to: board) && board.changeCount != changed
                    && board.availableType(from: [.png]) != nil
        if ok { clipboardLog.notice("Capture copied to general pasteboard") }
        else { clipboardLog.error("General pasteboard write not verified") }
        return ok
    }
    let copied = Thread.isMainThread ? write() : DispatchQueue.main.sync(execute: write)
    if copied && track { inexoHistoryRecord(bytes, count) }
    return copied ? 1 : 0
}

@_cdecl("inexo_clipboard_check")
public func inexoClipboardCheck() {
    DispatchQueue.main.async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard let sample = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { clipboardLog.error("Private image pasteboard: unavailable"); return }
        sample.setColor(.systemGreen, atX: 0, y: 0)
        guard let png = sample.representation(using: .png, properties: [:]),
              inexoPublishPNG(png, to: board), board.data(forType: .png) == png,
              let tiff = board.data(forType: .tiff), NSBitmapImageRep(data: tiff)?.pixelsWide == 2,
              let decoded = NSImage(pasteboard: board), decoded.size.width > 0 else {
            clipboardLog.error("Private image pasteboard: not verified")
            return
        }
        clipboardLog.notice("Private image pasteboard: PNG and TIFF verified")
    }
}
