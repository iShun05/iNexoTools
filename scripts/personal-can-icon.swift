// Local optional icon generator: original geometry, no external artwork.
import AppKit

guard CommandLine.arguments.count == 2 else { exit(64) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let choices = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
               ("128x128", 128), ("128x128@2x", 256), ("256x256", 256),
               ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)]
for (label, size) in choices {
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
    ctx.scaleBy(x: CGFloat(size), y: CGFloat(size))
    func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ tone: CGFloat) {
        ctx.setFillColor(red: tone, green: tone, blue: tone, alpha: 1)
        ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                           cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
    }
    // A flat charcoal plate and a silver-white can with a plain rim.
    fill(0.055, 0.055, 0.89, 0.89, 0.204, 0.125)
    fill(0.369, 0.235, 0.262, 0.478, 0.048, 0.932)
    fill(0.392, 0.694, 0.216, 0.063, 0.022, 0.68)
    guard let cg = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { exit(1) }
    try png.write(to: folder.appendingPathComponent("icon_\(label).png"), options: .atomic)
}
