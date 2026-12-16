// Build inexo-sensitive, then: swift tests/SensitiveOCR-smoke.swift <helper> <scratch PNG>
import AppKit
precondition(CommandLine.arguments.count == 3)
let picture = NSImage(size: NSSize(width: 1270,height: 470))
picture.lockFocus()
NSColor.white.setFill()
NSRect(x:0,y:0,width:1270,height:470).fill()
for (i,line) in ["demo@example.invalid", "+34 612 345 678", "1234 BCD"].enumerated() {
    (line as NSString).draw(at: NSPoint(x:80,y:330 - 110*i), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 64,weight:.medium),.foregroundColor:NSColor.black])
}
picture.unlockFocus()
let png = NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(using: .png, properties: [:])!
let fixture = URL(fileURLWithPath: CommandLine.arguments[2])
try png.write(to: fixture)
defer { try? FileManager.default.removeItem(at: fixture) }
let tool = Process()
tool.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
tool.arguments = [fixture.path]
let pipe = Pipe()
tool.standardOutput = pipe
try tool.run()
let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
tool.waitUntilExit()
let detections = try JSONSerialization.jsonObject(with: bytes) as! [[String: Any]]
precondition(tool.terminationStatus == 0)
precondition(detections.compactMap { $0["kind"] as? String }.sorted() == ["email", "phone", "plate"])
for box in detections {
    precondition(Set(box.keys) == ["kind", "x", "y", "w", "h"])
    let x = box["x"] as! Double, y = box["y"] as! Double
    let w = box["w"] as! Double, h = box["h"] as! Double
    precondition(x >= 0 && y >= 0 && w > 0 && h > 0 && x+w <= 1.00001 && y+h <= 1.00001)
}
print("PASS: tres categorías y solo coordenadas, incluso con espacios introducidos por Vision.")
