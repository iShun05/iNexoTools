import AppKit
import CoreGraphics

@main struct Regression {
    static func main() {
        let w = 40, h = 240, shift = 82
        var state: UInt32 = 125
        let rows: [UInt8] = (0..<(h + shift)).map { _ in
            state = (state &* 1_664_525) &+ 1_013_904_223
            return UInt8((state >> 24) & 255)
        }
        let combined = rows.enumerated().flatMap { y, row in
            (0..<w).map { x in UInt8((Int(row) + 2*x + ((x/4)*y)%30) % 256) }
        }
        let before = Array(combined[0..<(w*h)])
        let after = Array(combined[(w*shift)..<(w*(shift+h))])
        precondition(ScrollOverlap.find(before, after, width: w, height: h) == shift)
        precondition(ScrollOverlap.find(before, before, width: w, height: h) == nil)
        let flat = [UInt8](repeating: 100, count: w*h)
        precondition(ScrollOverlap.find(before, flat, width: w, height: h) == nil)

        func grayscale(_ bytes: [UInt8], height: Int = h) -> CGImage {
            CGImage(width: w, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent)!
        }
        let a = grayscale(before), b = grayscale(after)
        precondition(ScrollOverlap.find(ScrollOverlap.sample(a)!, ScrollOverlap.sample(b)!, width: w, height: h) == shift)
        if #available(macOS 14.0, *) {
            let bytes = ScrollCapture.join([a,b], shifts: [shift])!
            let rep = NSBitmapImageRep(data: bytes)!
            precondition(rep.pixelsHigh == h+shift && rep.pixelsWide == w)
            let reference = ScrollCapture.join([grayscale(combined, height: h+shift)], shifts: [])!
            let expected = NSBitmapImageRep(data: reference)!
            for y in [0,20,110,171,230,270,321] {
                let x = 7
                let color = rep.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                precondition(abs(Int((color.redComponent * 255).rounded()) - Int((expected.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!.redComponent * 255).rounded())) <= 4,
                             "Merged pixel differs at row \(y)")
            }
        }
        print("PASS: known scroll offset, duplicate rejection, unrelated frame rejection and verified stitched pixels.")
    }
}
