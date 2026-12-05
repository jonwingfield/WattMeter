import AppKit
import Foundation

/// Generates a native macOS `AppIcon.icns` (dark obsidian squircle with warm amber bolt)
/// directly in the Apple ICNS PNG container format without external `iconutil` dependencies.
guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon <output.icns>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])

func renderPNG(pixelSize: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let s = CGFloat(pixelSize)
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Background gradient
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let bgColors = [
        NSColor(calibratedRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.09, alpha: 1.0).cgColor
    ] as CFArray
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s / 2, y: s - inset),
            end: CGPoint(x: s / 2, y: inset),
            options: []
        )
    }

    // Warm radial glow behind bolt
    let glowColors = [
        NSColor(calibratedRed: 1.0, green: 0.60, blue: 0.10, alpha: 0.35).cgColor,
        NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.05, alpha: 0.0).cgColor
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        let center = CGPoint(x: s * 0.5, y: s * 0.52)
        ctx.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.36, options: [])
    }
    ctx.restoreGState()

    // Subtle rim highlight
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Lightning bolt polygon
    let bolt = CGMutablePath()
    bolt.move(to: CGPoint(x: s * 0.54, y: s * 0.78))
    bolt.addLine(to: CGPoint(x: s * 0.32, y: s * 0.48))
    bolt.addLine(to: CGPoint(x: s * 0.49, y: s * 0.48))
    bolt.addLine(to: CGPoint(x: s * 0.45, y: s * 0.22))
    bolt.addLine(to: CGPoint(x: s * 0.69, y: s * 0.53))
    bolt.addLine(to: CGPoint(x: s * 0.52, y: s * 0.53))
    bolt.closeSubpath()

    ctx.saveGState()
    ctx.addPath(bolt)
    ctx.clip()
    let boltColors = [
        NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.28, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 1.0, green: 0.52, blue: 0.08, alpha: 1.0).cgColor
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: boltColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: s / 2, y: s * 0.8),
            end: CGPoint(x: s / 2, y: s * 0.2),
            options: []
        )
    }
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard PNG-backed ICNS icon types across 1x and Retina 2x sizes
let entries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),   // 16@2x
    ("icp6", 64),
    ("ic12", 64),   // 32@2x
    ("ic07", 128),
    ("ic13", 256),  // 128@2x
    ("ic08", 256),
    ("ic14", 512),  // 256@2x
    ("ic09", 512),
    ("ic10", 1024)  // 512@2x
]

var body = Data()
var cache: [Int: Data] = [:]

for (tag, px) in entries {
    let png = cache[px] ?? {
        let rendered = renderPNG(pixelSize: px)
        cache[px] = rendered
        return rendered
    }()
    body.append(contentsOf: tag.utf8)
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)

try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: outputURL)
