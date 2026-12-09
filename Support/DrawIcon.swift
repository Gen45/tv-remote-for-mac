import AppKit

func color(_ hex: UInt32) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255,
        alpha: 1
    )
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius)
}

func stroke(_ points: [CGPoint], width: CGFloat, tint: NSColor) {
    let path = NSBezierPath()
    path.move(to: points[0])
    for point in points.dropFirst() {
        path.line(to: point)
    }
    path.lineWidth = width
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    tint.setStroke()
    path.stroke()
}

func render(_ pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }

    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)

    let plate = rounded(100, 100, 824, 824, 182)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowBlurRadius = 34
    shadow.shadowOffset = NSSize(width: 0, height: -16)
    shadow.set()
    color(0x102527).setFill()
    plate.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x244247), ending: color(0x102528))!.draw(in: plate, angle: -65)
    let lip = rounded(104, 104, 816, 816, 178)
    color(0x577378).withAlphaComponent(0.65).setStroke()
    lip.lineWidth = 4
    lip.stroke()

    let body = rounded(354, 224, 316, 576, 115)
    color(0x0c2022).setFill()
    body.fill()
    body.lineWidth = 7
    color(0x577278).setStroke()
    body.stroke()

    let bowl = NSBezierPath(ovalIn: NSRect(x: 382, y: 508, width: 260, height: 260))
    color(0x234248).setFill()
    bowl.fill()
    let disc = NSBezierPath(ovalIn: NSRect(x: 456, y: 582, width: 112, height: 112))
    color(0xb9efe2).setFill()
    disc.fill()

    let arrow = color(0xb4ddd7)
    stroke([CGPoint(x: 499, y: 713), CGPoint(x: 512, y: 726), CGPoint(x: 525, y: 713)], width: 13, tint: arrow)
    stroke([CGPoint(x: 499, y: 563), CGPoint(x: 512, y: 550), CGPoint(x: 525, y: 563)], width: 13, tint: arrow)
    stroke([CGPoint(x: 437, y: 651), CGPoint(x: 424, y: 638), CGPoint(x: 437, y: 625)], width: 13, tint: arrow)
    stroke([CGPoint(x: 587, y: 651), CGPoint(x: 600, y: 638), CGPoint(x: 587, y: 625)], width: 13, tint: arrow)

    color(0x577278).setFill()
    for x in [CGFloat(420), 526] {
        rounded(x, 418, 78, 42, 21).fill()
    }
    color(0x3a6065).setFill()
    rounded(468, 308, 88, 47, 23.5).fill()

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return png
}

func iconElement(_ type: String, _ payload: Data) -> Data {
    var length = UInt32(payload.count + 8).bigEndian
    let header = Data(type.utf8) + withUnsafeBytes(of: &length) { Data($0) }
    return header + payload
}

let representations = [
    ("icp4", 16), ("icp5", 32), ("ic07", 128), ("ic08", 256), ("ic09", 512),
    ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512), ("ic10", 1024)
]
let body = try representations.reduce(into: Data()) { data, representation in
    data.append(iconElement(representation.0, try render(representation.1)))
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try iconElement("icns", body).write(to: output)
