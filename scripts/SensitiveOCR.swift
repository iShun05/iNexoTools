import Foundation
import Darwin
import Vision
import ImageIO

struct Hit: Encodable {
    let kind: String
    let x, y, w, h: Double
}

let patterns: [(String, String)] = [
    ("email", #"(?i)[a-z0-9.!#$%&'*+/=?^_`{|}~-]+[ \t]?@[ \t]?[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:[ \t]?\.[ \t]?[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+"#),
    ("phone", #"(?<![\w+])(?:(?:\+|00)\d{1,3}[ .-]?)?(?:[6789](?:[ .-]?\d){8})(?!\w)"#),
    ("plate", #"(?i)(?<!\w)\d{4}[ .-]?[BCDFGHJKLMNPRSTVWXYZ]{3}(?!\w)"#),
]

func detect(_ path: String) throws -> [Hit] {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw CocoaError(.fileReadCorruptFile) }
    let regexes = try patterns.map { (try NSRegularExpression(pattern: $0.1), $0.0) }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    let supported = try request.supportedRecognitionLanguages()
    let preferred = ["es-ES", "en-US"].filter { supported.contains($0) }
    if !preferred.isEmpty { request.recognitionLanguages = preferred }
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])

    var hits: [Hit] = []
    for observation in request.results ?? [] {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let text = candidate.string
        for (regex, kind) in regexes {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                // Vision can return no range box. When that happens mark the complete line.
                let r = (try? candidate.boundingBox(for: range))?.boundingBox ?? observation.boundingBox
                let unclamped = r.insetBy(dx: -0.003, dy: -0.004)
                let rect = unclamped.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                if !rect.isEmpty {
                    hits.append(Hit(kind: kind, x: rect.minX, y: 1 - rect.maxY, w: rect.width, h: rect.height))
                    if hits.count >= 200 { return hits }
                }
            }
        }
    }
    return hits
}

do {
    guard CommandLine.arguments.count == 2 else { exit(64) }
    // Keep an unresponsive system OCR service from blocking the editor.
    alarm(20)
    let result = try JSONEncoder().encode(detect(CommandLine.arguments[1]))
    FileHandle.standardOutput.write(result)
} catch {
    // Deliberately never log text, file paths or system diagnostics containing input.
    exit(1)
}
