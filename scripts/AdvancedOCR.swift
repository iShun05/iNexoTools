import Foundation
import Vision
import ImageIO
import UniformTypeIdentifiers

struct OCRFailure: Error {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Piece {
    let text: String
    let box: CGRect
}

func xGroups(_ pieces: [Piece], gap: CGFloat) -> [Piece] {
    var result: [Piece] = []
    for piece in pieces.sorted(by: { $0.box.minX < $1.box.minX }) {
        if let prior = result.last, piece.box.minX - prior.box.maxX < gap {
            result[result.count - 1] = Piece(text: prior.text + " " + piece.text,
                                               box: prior.box.union(piece.box))
        } else {
            result.append(piece)
        }
    }
    return result
}

func csvField(_ content: String) -> String {
    // All values are literal text; do not let an exported formula execute in a spreadsheet.
    let lead = content.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0)
        && !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }
    let dangerous = lead.map { "=+-@＝＋－＠".unicodeScalars.contains($0) } ?? false
    let leadingControl = content.first.map { "\t\r\n".contains($0) } ?? false
    let value = dangerous || leadingControl ? "'" + content : content
    return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

func table(_ image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    let supported = try request.supportedRecognitionLanguages()
    let preferred = ["es-ES", "en-US"].filter { supported.contains($0) }
    if !preferred.isEmpty { request.recognitionLanguages = preferred }
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    var pieces: [Piece] = []
    let regex = try NSRegularExpression(pattern: "\\S+")
    for line in (request.results ?? []).prefix(2000) {
        guard let candidate = line.topCandidates(1).first, candidate.confidence >= 0.30 else { continue }
        let string = candidate.string
        for match in regex.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
            guard let range = Range(match.range, in: string), let box = try? candidate.boundingBox(for: range),
                  !box.boundingBox.isEmpty else { continue }
            pieces.append(Piece(text: String(string[range]), box: box.boundingBox))
            if pieces.count > 8000 { throw OCRFailure("Selecciona una tabla más pequeña.") }
        }
    }
    guard pieces.count >= 4 else { throw OCRFailure("No encontré una tabla. Ajusta la selección para incluir los encabezados y al menos dos filas.") }
    let heights = pieces.map(\.box.height).sorted()
    let h = heights[heights.count / 2]
    let tolerance = max(0.002, min(0.035, h * 0.60))
    let medianWord = pieces.map { $0.box.width / max(CGFloat($0.text.count), 1) }.sorted()[pieces.count / 2]
    let gap = max(0.009, min(0.055, medianWord * 3.2))
    var bands: [[Piece]] = []
    var centers: [CGFloat] = []
    for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
        if let center = centers.last, abs(center - piece.box.midY) <= tolerance {
            let i = centers.count - 1
            bands[i].append(piece)
        } else {
            centers.append(piece.box.midY)
            bands.append([piece])
        }
    }
    let rows = bands.map { xGroups($0, gap: gap) }
    // Table evidence: adjacent rows with recurrent, genuinely separated columns.
    var best: [[Piece]] = []
    var bestAnchors: [CGFloat] = []
    let alignment = max(0.013, min(0.04, gap * 1.15))
    for index in rows.indices where (2...20).contains(rows[index].count) {
        let anchors = rows[index].map(\.box.minX)
        func matches(_ row: [Piece]) -> Bool {
            let count = Set(row.compactMap { cell in
                anchors.indices.min(by: { abs(anchors[$0] - cell.box.minX) < abs(anchors[$1] - cell.box.minX) })
                    .flatMap { abs(anchors[$0] - cell.box.minX) <= alignment ? $0 : nil }
            }).count
            return count >= max(2, (anchors.count + 1) / 2)
        }
        var lo = index
        var hi = index
        while lo > 0, centers[lo - 1] - centers[lo] <= max(0.03, h * 4.5),
              matches(rows[lo - 1]) { lo -= 1 }
        while hi + 1 < rows.count, centers[hi] - centers[hi + 1] <= max(0.03, h * 4.5),
              matches(rows[hi + 1]) { hi += 1 }
        if hi - lo + 1 > best.count || (hi - lo + 1 == best.count && anchors.count > bestAnchors.count) {
            best = Array(rows[lo...hi])
            bestAnchors = anchors
        }
    }
    guard best.count >= 2 else { throw OCRFailure("No pude distinguir columnas alineadas. Selecciona solo la tabla o usa OCR de texto.") }
    return best.map { row in
        var values = Array(repeating: "", count: bestAnchors.count)
        for cell in row {
            let idx = bestAnchors.indices.last { cell.box.minX >= bestAnchors[$0] - alignment } ?? 0
            values[idx] += (values[idx].isEmpty ? "" : " ") + cell.text
        }
        return values.map(csvField).joined(separator: ",")
    }.joined(separator: "\r\n") + "\r\n"
}

func qr(_ image: CGImage) throws -> String {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let payloads = (request.results ?? []).sorted { a, b in
        let ay = (a.boundingBox.midY * 64).rounded()
        let by = (b.boundingBox.midY * 64).rounded()
        return ay == by ? a.boundingBox.midX < b.boundingBox.midX : ay > by
    }.prefix(32).compactMap(\.payloadStringValue).filter { !$0.isEmpty }
    guard !payloads.isEmpty else { throw OCRFailure("No encontré un código QR con texto legible en la selección.") }
    return payloads.joined(separator: "\n")
}

func run() throws -> String {
    let args = CommandLine.arguments
    guard args.count == 3, args[1] == "csv" || args[1] == "qr" else {
        throw OCRFailure("Uso: inexo-advanced-ocr csv|qr captura.png")
    }
    let url = URL(fileURLWithPath: args[2])
    let attrs = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let size = attrs.fileSize,
          size > 0, size <= 64 * 1024 * 1024 else { throw OCRFailure("La captura no es un archivo válido o pesa demasiado.") }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetType(source) as String? == UTType.png.identifier,
          let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
          w > 0, h > 0, w <= 16000, h <= 16000, h <= 50_000_000 / w,
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw OCRFailure("La captura PNG no se puede leer o supera el máximo de 50 megapíxeles.")
    }
    return try args[1] == "csv" ? table(image) : qr(image)
}

let watchdog = DispatchWorkItem {
    FileHandle.standardError.write(Data("El análisis tardó demasiado. Prueba con una selección más pequeña.\n".utf8))
    _exit(1)
}
DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 22, execute: watchdog)
do {
    let value = try run()
    watchdog.cancel()
    guard value.utf8.count <= 1_000_000 else { throw OCRFailure("Resultado demasiado grande.") }
    FileHandle.standardOutput.write(Data(value.utf8))
} catch {
    let text = (error as? OCRFailure)?.description ?? "No se pudo analizar la captura localmente."
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}
