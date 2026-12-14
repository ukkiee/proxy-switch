// Draws the Proxy Switch app icon and writes it as an .icns file.
//
//   swift scripts/make-icon.swift Resources/AppIcon.icns
//
// Every size is drawn from vectors at its own pixel size rather than scaled
// down from 1024, so the 16 and 32 px icons stay crisp. Only AppKit and
// CoreGraphics are used; iconutil packs the iconset.
import AppKit
import CoreGraphics
import Foundation

// All geometry is in a 1024-unit canvas, y up, laid out on the macOS app icon
// grid: an 824-unit plate with 100 units of margin for the shadow.
enum Grid {
    static let canvas: CGFloat = 1024
    static let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    static let plateRadius: CGFloat = 185.4
}

// The glyph: a request comes in from below and forks. The faint branch keeps
// going up to where it was headed; the solid branch turns right to somewhere
// else. Line width is chosen so it is still about 1.6 px at 16 px.
enum Glyph {
    static let lineWidth: CGFloat = 104
    static let headLength: CGFloat = 160
    static let headWidth: CGFloat = 272
    static let stemX: CGFloat = 360
    static let stemBottom: CGFloat = 230
    static let forkY: CGFloat = 370
    static let straightTip: CGFloat = 860
    static let turnY: CGFloat = 510
    static let turnTip: CGFloat = 812
    static let faintAlpha: CGFloat = 0.5
}

// Calm single-hue teal, lighter at the top.
enum Palette {
    static let top: [CGFloat] = [0.247, 0.663, 0.698, 1]
    static let bottom: [CGFloat] = [0.086, 0.392, 0.459, 1]
    static let rim: [CGFloat] = [1, 1, 1, 0.18]
    static let shadow: [CGFloat] = [0, 0, 0, 0.30]
}

// The ten files iconutil requires in an .iconset: (points, scale).
let iconsetEntries: [(points: Int, scale: Int)] = [16, 32, 128, 256, 512].flatMap { [($0, 1), ($0, 2)] }

enum IconError: Error, CustomStringConvertible {
    case usage
    case badOutputExtension(String)
    case contextFailed(Int)
    case encodeFailed(Int)
    case iconutilFailed(Int32)

    var description: String {
        switch self {
        case .usage: return "usage: swift scripts/make-icon.swift <output.icns>"
        case .badOutputExtension(let path): return "output must end in .icns: \(path)"
        case .contextFailed(let px): return "could not create a \(px) px bitmap context"
        case .encodeFailed(let px): return "could not encode the \(px) px PNG"
        case .iconutilFailed(let status): return "iconutil exited with status \(status)"
        }
    }
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ c: [CGFloat]) -> CGColor {
    CGColor(colorSpace: sRGB, components: c)!
}

func drawArrowHead(_ ctx: CGContext, tip: CGPoint, direction: CGVector) {
    let len = (direction.dx * direction.dx + direction.dy * direction.dy).squareRoot()
    let ux = direction.dx / len, uy = direction.dy / len
    let base = CGPoint(x: tip.x - ux * Glyph.headLength, y: tip.y - uy * Glyph.headLength)
    let half = Glyph.headWidth / 2
    let head = CGMutablePath()
    head.move(to: tip)
    head.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
    head.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
    head.closeSubpath()
    // Stroking the triangle with a round join softens its corners without
    // changing where the tip sits by more than a few units.
    ctx.addPath(head)
    ctx.setLineWidth(28)
    ctx.setLineJoin(.round)
    ctx.drawPath(using: .fillStroke)
}

func drawGlyph(_ ctx: CGContext) {
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let white = color([1, 1, 1, 1])
    ctx.setStrokeColor(white)
    ctx.setFillColor(white)

    // Faint branch first so the solid stem covers the shared fork point. It is
    // drawn opaque inside a transparency layer so the overlapping shaft, head
    // fill and head stroke fade as one shape instead of stacking their alpha.
    ctx.saveGState()
    ctx.setAlpha(Glyph.faintAlpha)
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.setLineWidth(Glyph.lineWidth)
    let straightEnd = Glyph.straightTip - Glyph.headLength + 8
    ctx.move(to: CGPoint(x: Glyph.stemX, y: Glyph.forkY))
    ctx.addLine(to: CGPoint(x: Glyph.stemX, y: straightEnd))
    ctx.strokePath()
    drawArrowHead(ctx, tip: CGPoint(x: Glyph.stemX, y: Glyph.straightTip), direction: CGVector(dx: 0, dy: 1))
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    ctx.setLineWidth(Glyph.lineWidth)
    let turnEnd = Glyph.turnTip - Glyph.headLength + 8
    let bend = Glyph.turnY - Glyph.forkY
    let path = CGMutablePath()
    path.move(to: CGPoint(x: Glyph.stemX, y: Glyph.stemBottom))
    path.addLine(to: CGPoint(x: Glyph.stemX, y: Glyph.forkY))
    path.addQuadCurve(to: CGPoint(x: Glyph.stemX + bend, y: Glyph.turnY),
                      control: CGPoint(x: Glyph.stemX, y: Glyph.turnY))
    path.addLine(to: CGPoint(x: turnEnd, y: Glyph.turnY))
    ctx.addPath(path)
    ctx.strokePath()
    drawArrowHead(ctx, tip: CGPoint(x: Glyph.turnTip, y: Glyph.turnY), direction: CGVector(dx: 1, dy: 0))
}

func drawIcon(_ ctx: CGContext) {
    let plate = CGPath(roundedRect: Grid.plate, cornerWidth: Grid.plateRadius,
                       cornerHeight: Grid.plateRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(Palette.shadow))
    ctx.addPath(plate)
    ctx.setFillColor(color(Palette.bottom))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(plate)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: sRGB,
                              colors: [color(Palette.top), color(Palette.bottom)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: Grid.plate.maxY),
                           end: CGPoint(x: 0, y: Grid.plate.minY), options: [])
    drawGlyph(ctx)
    ctx.restoreGState()

    // A thin light rim reads as the glass edge and separates the plate from
    // dark backgrounds.
    ctx.addPath(CGPath(roundedRect: Grid.plate.insetBy(dx: 3, dy: 3), cornerWidth: Grid.plateRadius - 3,
                       cornerHeight: Grid.plateRadius - 3, transform: nil))
    ctx.setStrokeColor(color(Palette.rim))
    ctx.setLineWidth(6)
    ctx.strokePath()
}

func renderPNG(pixels: Int) throws -> Data {
    guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                              bytesPerRow: 0, space: sRGB,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw IconError.contextFailed(pixels)
    }
    let scale = CGFloat(pixels) / Grid.canvas
    ctx.scaleBy(x: scale, y: scale)
    drawIcon(ctx)
    guard let image = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw IconError.encodeFailed(pixels)
    }
    return png
}

func run(arguments: [String]) throws {
    guard arguments.count == 2 else { throw IconError.usage }
    let output = URL(fileURLWithPath: arguments[1])
    guard output.pathExtension == "icns" else { throw IconError.badOutputExtension(output.path) }

    let fm = FileManager.default
    let work = fm.temporaryDirectory.appendingPathComponent("make-icon-\(UUID().uuidString)")
    let iconset = work.appendingPathComponent("AppIcon.iconset")
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }

    for entry in iconsetEntries {
        let suffix = entry.scale == 1 ? "" : "@\(entry.scale)x"
        let name = "icon_\(entry.points)x\(entry.points)\(suffix).png"
        try renderPNG(pixels: entry.points * entry.scale).write(to: iconset.appendingPathComponent(name))
    }

    try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", "-o", output.path, iconset.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw IconError.iconutilFailed(tool.terminationStatus) }
    print("icon: \(output.path)")
}

do {
    try run(arguments: CommandLine.arguments)
} catch {
    FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    exit(1)
}
