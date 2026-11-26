import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let canvas: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ictool = "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 255) / 255,
        green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255,
        alpha: alpha
    )
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

func arch(centerX: CGFloat, baseY: CGFloat, width: CGFloat, height: CGFloat, closed: Bool) -> CGPath {
    let radius = width / 2
    let path = CGMutablePath()
    path.move(to: CGPoint(x: centerX - radius, y: baseY))
    path.addLine(to: CGPoint(x: centerX - radius, y: baseY + height - radius))
    path.addArc(center: CGPoint(x: centerX, y: baseY + height - radius), radius: radius, startAngle: .pi, endAngle: 0, clockwise: true)
    path.addLine(to: CGPoint(x: centerX + radius, y: baseY))
    if closed { path.closeSubpath() }
    return path
}

func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> CGColor {
    func channel(_ shift: UInt32) -> CGFloat {
        let from = CGFloat(a >> shift & 255)
        let to = CGFloat(b >> shift & 255)
        return (from + (to - from) * t) / 255
    }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
}

let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
let tunnelX: CGFloat = 440
let tunnelBase: CGFloat = 250
let tunnelWidth: CGFloat = 450
let tunnelHeight: CGFloat = 500
let vanishing = CGPoint(x: tunnelX, y: 440)

func drawTunnel(_ ctx: CGContext) {
    ctx.drawRadialGradient(
        gradient([color(0x37E0FF, 0.40), color(0x37E0FF, 0)], [0, 1]),
        startCenter: vanishing, startRadius: 0, endCenter: vanishing, endRadius: 400, options: []
    )
    let rings = 6
    for index in 0..<rings {
        let t = CGFloat(index) / CGFloat(rings - 1)
        let scale = 1 - t * 0.78
        let base = tunnelBase + (vanishing.y - 70 - tunnelBase) * t
        ctx.addPath(arch(centerX: tunnelX, baseY: base, width: tunnelWidth * scale, height: tunnelHeight * scale, closed: true))
        ctx.setFillColor(mix(0x10164A, 0xC9FAFF, pow(t, 1.6)))
        ctx.fillPath()
    }
    ctx.saveGState()
    ctx.addPath(arch(centerX: tunnelX, baseY: tunnelBase - 4, width: tunnelWidth + 36, height: tunnelHeight + 18, closed: false))
    ctx.setLineWidth(36)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([color(0xFFFFFF), color(0xB9C6FF)], [0, 1]),
        start: CGPoint(x: tunnelX, y: tunnelBase + tunnelHeight + 20), end: CGPoint(x: tunnelX, y: tunnelBase), options: extend
    )
    ctx.restoreGState()
}

func drawRoute(_ ctx: CGContext) {
    let road = CGMutablePath()
    road.move(to: CGPoint(x: tunnelX - 70, y: 60))
    road.addLine(to: CGPoint(x: vanishing.x - 9, y: vanishing.y - 70))
    road.addLine(to: CGPoint(x: vanishing.x + 9, y: vanishing.y - 70))
    road.addLine(to: CGPoint(x: tunnelX + 70, y: 60))
    road.closeSubpath()
    ctx.saveGState()
    ctx.addPath(road)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([color(0x5EE9FF), color(0xE6FDFF)], [0, 1]),
        start: CGPoint(x: tunnelX, y: 60), end: CGPoint(x: tunnelX, y: vanishing.y - 70), options: extend
    )
    ctx.restoreGState()

    let bypassX: CGFloat = 790
    let bypass = CGMutablePath()
    bypass.move(to: CGPoint(x: tunnelX + 30, y: 150))
    bypass.addCurve(to: CGPoint(x: bypassX, y: 330), control1: CGPoint(x: tunnelX + 260, y: 150), control2: CGPoint(x: bypassX, y: 200))
    bypass.addLine(to: CGPoint(x: bypassX, y: 630))
    ctx.addPath(bypass)
    ctx.setStrokeColor(color(0xFFB547))
    ctx.setLineWidth(46)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: bypassX - 62, y: 610))
    arrow.addLine(to: CGPoint(x: bypassX, y: 730))
    arrow.addLine(to: CGPoint(x: bypassX + 62, y: 610))
    arrow.closeSubpath()
    ctx.addPath(arrow)
    ctx.setFillColor(color(0xFFB547))
    ctx.fillPath()
}

func layer(_ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(
        data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: canvas / 824, y: canvas / 824)
    ctx.translateBy(x: -100, y: -100)
    draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("cannot write \(url.path)") }
}

func group(_ name: String, glass: Bool) -> [String: Any] {
    [
        "layers": [["image-name": "\(name).png", "name": name, "glass": glass]],
        "shadow": ["kind": "neutral", "opacity": 0.5],
        "specular": true,
        "translucency": ["enabled": false, "value": 0.5],
    ]
}

func export(_ document: URL, pixels: Int, to url: URL) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ictool)
    process.arguments = [
        document.path, "--export-image", "--output-file", url.path, "--platform", "macOS",
        "--rendition", "Default", "--width", "\(pixels)", "--height", "\(pixels)", "--scale", "1",
    ]
    try! process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("ictool failed to render \(pixels)px") }
}

func exportLegacy(_ document: URL, pixels: Int, to url: URL) {
    let full = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("splitconnect-icon-\(pixels).png")
    export(document, pixels: pixels, to: full)
    let source = CGImageSourceCreateWithURL(full as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let size = CGFloat(pixels)
    let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.012), blur: size * 0.03, color: color(0x000000, 0.35))
    ctx.draw(image, in: CGRect(x: size * 100 / 1024, y: size * 100 / 1024, width: size * 824 / 1024, height: size * 824 / 1024))
    writePNG(ctx.makeImage()!, to: url)
    try? FileManager.default.removeItem(at: full)
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else {
    print("usage: swift Scripts/render-app-icon.swift <AppIcon.icon> <AppIcon.appiconset> [preview.png]")
    exit(1)
}
let document = URL(fileURLWithPath: arguments[0], isDirectory: true)
let iconSet = URL(fileURLWithPath: arguments[1], isDirectory: true)
let manager = FileManager.default

try? manager.removeItem(at: document)
try manager.createDirectory(at: document.appendingPathComponent("Assets"), withIntermediateDirectories: true)
writePNG(layer(drawTunnel), to: document.appendingPathComponent("Assets/tunnel.png"))
writePNG(layer(drawRoute), to: document.appendingPathComponent("Assets/route.png"))
let iconJSON: [String: Any] = [
    "fill": ["linear-gradient": ["extended-srgb:0.20000,0.25490,0.62745,1.00000", "extended-srgb:0.02745,0.03922,0.13333,1.00000"]],
    "groups": [group("route", glass: true), group("tunnel", glass: false)],
    "supported-platforms": ["squares": ["macOS"]],
]
try JSONSerialization.data(withJSONObject: iconJSON, options: [.prettyPrinted, .sortedKeys])
    .write(to: document.appendingPathComponent("icon.json"))

try manager.createDirectory(at: iconSet, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        exportLegacy(document, pixels: points * scale, to: iconSet.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconSet.appendingPathComponent("Contents.json"))

if arguments.count > 2 {
    export(document, pixels: 1024, to: URL(fileURLWithPath: arguments[2]))
}
print("Done: \(document.path), \(iconSet.path)")
