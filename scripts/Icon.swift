import AppKit

// Draw the notebook and its opposing page turns at each native icon resolution.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
func draw(_ size: Int, scale: Int) throws {
    let side = size * scale
    guard
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
    else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = graphics
    let ctx = graphics.cgContext
    let ratio = CGFloat(side) / 1024
    ctx.scaleBy(x: ratio, y: ratio)
    let tile = NSBezierPath(
        roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 186, yRadius: 186)
    let dark = NSColor(srgbRed: 0.02, green: 0.18, blue: 0.23, alpha: 1)
    let bright = NSColor(srgbRed: 0.06, green: 0.64, blue: 0.55, alpha: 1)
    NSGradient(starting: dark, ending: bright)?.draw(in: tile, angle: 62)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: 286, y: 228, width: 462, height: 568), xRadius: 60, yRadius: 60)
        .fill()
    dark.setStroke()
    for y in [355, 512, 669] {
        let binding = NSBezierPath()
        binding.move(to: NSPoint(x: 239, y: y))
        binding.line(to: NSPoint(x: 337, y: y))
        binding.lineWidth = 43
        binding.lineCapStyle = .round
        binding.stroke()
    }
    for i in 0..<2 {
        ctx.saveGState()
        ctx.translateBy(x: 547, y: 512)
        if i == 1 { ctx.rotate(by: .pi) }
        (i == 0 ? bright : dark).setStroke()
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: -130, y: 0))
        arrow.curve(
            to: NSPoint(x: 106, y: 72), controlPoint1: NSPoint(x: -127, y: 133),
            controlPoint2: NSPoint(x: 33, y: 175))
        arrow.move(to: NSPoint(x: 25, y: 64))
        arrow.line(to: NSPoint(x: 111, y: 64))
        arrow.line(to: NSPoint(x: 111, y: 150))
        arrow.lineWidth = 42
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.stroke()
        ctx.restoreGState()
    }
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
}
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] { try draw(size, scale: scale) }
}

// ICNS is a big-endian chunk container. Embed each PNG at its native scale.
func chunk(_ tag: String, _ bytes: Data) -> Data {
    var length = UInt32(bytes.count + 8).bigEndian
    var result = Data(tag.utf8)
    withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
    result.append(bytes)
    return result
}
var icons = Data()
for (size, normal, retina) in [
    (16, "icp4", "ic11"), (32, "icp5", "ic12"), (128, "ic07", "ic13"), (256, "ic08", "ic14"),
    (512, "ic09", "ic10"),
] {
    let stem = "icon_\(size)x\(size)"
    for (key, suffix) in [(normal, ".png"), (retina, "@2x.png")] {
        let png = try Data(contentsOf: folder.appendingPathComponent(stem + suffix))
        icons.append(chunk(key, png))
    }
}
try chunk("icns", icons).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
