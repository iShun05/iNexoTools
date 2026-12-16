// Build the helper first, then: swift tests/AdvancedOCR-smoke.swift <helper> <empty scratch dir>
import AppKit
import CoreImage.CIFilterBuiltins
let args = CommandLine.arguments
precondition(args.count == 3)
let dir = URL(fileURLWithPath: args[2], isDirectory: true)
let payload = "https://example.invalid/path?q=offline"
let filter = CIFilter.qrCodeGenerator()
filter.message = Data(payload.utf8)
let qr = filter.outputImage!.transformed(by: .init(scaleX: 12, y: 12))
let bounds = qr.extent.insetBy(dx: -32, dy: -32)
let code = qr.composited(over: CIImage(color: .white).cropped(to: bounds))
let qrRep = NSBitmapImageRep(cgImage: CIContext().createCGImage(code, from: bounds)!)
let qrURL = dir.appendingPathComponent("qr.png")
try qrRep.representation(using: .png, properties: [:])!.write(to: qrURL)
let tableImage = NSImage(size: .init(width: 940, height: 360))
tableImage.lockFocus()
NSColor.white.setFill()
NSRect(x: 0, y: 0, width: 940, height: 360).fill()
for (i, row) in [["Nombre", "Estado", "Código"], ["Ana López", "Activo", "@SUM"],
                 ["Pedro Ruiz", "Pendiente", "ABC-12"]].enumerated() {
    for (j, value) in row.enumerated() {
        (value as NSString).draw(at: .init(x: 40 + j * 295, y: 260 - i * 75),
          withAttributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black])
    }
}
tableImage.unlockFocus()
let tableURL = dir.appendingPathComponent("tabla.png")
try NSBitmapImageRep(data: tableImage.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: tableURL)
func check(_ mode: String, _ path: URL) throws -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: args[1])
    process.arguments = [mode, path.path]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}
let qrResult = try check("qr", qrURL)
precondition(qrResult.0 == 0 && qrResult.1 == payload, "QR literal")
let tableResult = try check("csv", tableURL)
precondition(tableResult.0 == 0 && tableResult.1.contains("\"Nombre\",\"Estado\"")
    && tableResult.1.contains("'@SUM"), "CSV literal: \(tableResult)")
let wrongResult = try check("csv", qrURL)
precondition(wrongResult.0 != 0 && wrongResult.1.isEmpty, "Reject no table")
print("OK: QR literal, CSV columns, formula protection, rejects non-table.")
