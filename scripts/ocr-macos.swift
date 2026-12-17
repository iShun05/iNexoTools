import Foundation
import Vision
import ImageIO

func readImage(_ path: String) throws -> String {
    let source = URL(fileURLWithPath: path) as CFURL
    guard let input = CGImageSourceCreateWithURL(source, nil),
          let image = CGImageSourceCreateImageAtIndex(input, 0, nil)
    else { throw CocoaError(.fileReadCorruptFile) }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let supported = try request.supportedRecognitionLanguages()
    let preferred = ["es-ES", "en-US"].filter { supported.contains($0) }
    if !preferred.isEmpty { request.recognitionLanguages = preferred }
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

alarm(30) // si Vision se cuelga, que no deje la app ocupada para siempre
do {
    guard CommandLine.arguments.count == 2 else { exit(64) }
    print(try readImage(CommandLine.arguments[1]))
} catch {
    FileHandle.standardError.write(Data("No se pudo leer el texto.\n".utf8))
    exit(1)
}
