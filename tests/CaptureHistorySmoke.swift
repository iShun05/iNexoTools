import Foundation
import AppKit

@main struct CaptureHistorySmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { exit(64) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let dir = root.appendingPathComponent("History", isDirectory: true)
        let png = Data([137,80,78,71,13,10,26,10] + Array(repeating: UInt8(0), count: 40))
        let store = InexoHistoryStore(directory: dir, maxBytes: 96, maxCount: 2, lifetime: 30)
        let empty = try store.prune()
        precondition(empty.isEmpty)
        for _ in 0..<4 { try store.add(png) }
        let bounded = try store.prune()
        precondition(bounded.count == 2)
        let result = try store.data(bounded[0])
        precondition(result == png)
        try Data("keep".utf8).write(to: dir.appendingPathComponent("unmanaged.txt"))
        let link = dir.appendingPathComponent(UUID().uuidString + ".png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bounded[0].url)
        let expired = try store.prune(now: Date().addingTimeInterval(31))
        precondition(expired.isEmpty)
        precondition(FileManager.default.fileExists(atPath: dir.appendingPathComponent("unmanaged.txt").path))
        let facts = try FileManager.default.attributesOfItem(atPath: link.path)
        precondition(facts[.type] as? FileAttributeType == .typeSymbolicLink)
        let otherRoot = root.appendingPathComponent("HistoryAlias")
        try FileManager.default.createSymbolicLink(at: otherRoot, withDestinationURL: dir)
        let alias = InexoHistoryStore(directory: otherRoot)
        let aliasItems = try alias.prune()
        precondition(aliasItems.isEmpty)
        print("PASS: optional storage bounds, reuse, expiration, unmanaged files and symlink protection.")
    }
}
