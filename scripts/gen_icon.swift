import AppKit
import CoreGraphics

let size: CGFloat = 1024
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext

// macOS Sequoia/BigSur standard squircle padding (~100pt margin on 1024 canvas)
let cardRect = CGRect(x: 96, y: 96, width: 832, height: 832)
let cornerRadius: CGFloat = 188
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

// Drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -20), blur: 42, color: NSColor(calibratedWhite: 0, alpha: 0.42).cgColor)
ctx.addPath(cardPath)
ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.15, alpha: 1.0).cgColor)
ctx.fillPath()
ctx.restoreGState()

// Clip to squircle and draw rich dark slate gradient background
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()

let colorSpace = CGColorSpaceCreateDeviceRGB()
let bgColors = [
    NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.23, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.13, alpha: 1.0).cgColor
] as CFArray
let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 512, y: 928), end: CGPoint(x: 512, y: 96), options: [])

// Subtle top glow
let glowColors = [
    NSColor(calibratedRed: 0.39, green: 0.40, blue: 0.95, alpha: 0.28).cgColor,
    NSColor(calibratedRed: 0.06, green: 0.73, blue: 0.51, alpha: 0.0).cgColor
] as CFArray
let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
ctx.drawRadialGradient(glowGrad, startCenter: CGPoint(x: 340, y: 780), startRadius: 20, endCenter: CGPoint(x: 512, y: 600), endRadius: 520, options: [])

// Subtle grid lines
ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.06).cgColor)
ctx.setLineWidth(4)
for y in stride(from: CGFloat(260), through: 740, by: 160) {
    ctx.move(to: CGPoint(x: 180, y: y))
    ctx.addLine(to: CGPoint(x: 844, y: y))
}
ctx.strokePath()

// Helper to draw gradient bar
func drawBar(rect: CGRect, top: NSColor, bottom: NSColor) {
    ctx.saveGState()
    let bp = CGPath(roundedRect: rect, cornerWidth: 32, cornerHeight: 32, transform: nil)
    ctx.addPath(bp)
    ctx.clip()
    let g = CGGradient(colorsSpace: colorSpace, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    ctx.restoreGState()
}

// 3 Bars: Codex Indigo -> Dual -> Antigravity Emerald
drawBar(
    rect: CGRect(x: 232, y: 236, width: 132, height: 260),
    top: NSColor(calibratedRed: 0.55, green: 0.58, blue: 0.98, alpha: 1.0),
    bottom: NSColor(calibratedRed: 0.31, green: 0.28, blue: 0.90, alpha: 1.0)
)
drawBar(
    rect: CGRect(x: 446, y: 236, width: 132, height: 390),
    top: NSColor(calibratedRed: 0.44, green: 0.53, blue: 0.97, alpha: 1.0),
    bottom: NSColor(calibratedRed: 0.26, green: 0.35, blue: 0.88, alpha: 1.0)
)
drawBar(
    rect: CGRect(x: 660, y: 236, width: 132, height: 520),
    top: NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 1.0),
    bottom: NSColor(calibratedRed: 0.02, green: 0.59, blue: 0.41, alpha: 1.0)
)

// Ascending sparkline curve + node dots
let pts = [
    CGPoint(x: 298, y: 560),
    CGPoint(x: 512, y: 690),
    CGPoint(x: 726, y: 804)
]
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 16, color: NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 0.65).cgColor)
ctx.setStrokeColor(NSColor.white.cgColor)
ctx.setLineWidth(24)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.move(to: pts[0])
ctx.addLine(to: pts[1])
ctx.addLine(to: pts[2])
ctx.strokePath()
ctx.restoreGState()

for (i, pt) in pts.enumerated() {
    let r: CGFloat = i == 2 ? 30 : 22
    let fill = i == 2
        ? NSColor(calibratedRed: 0.06, green: 0.73, blue: 0.51, alpha: 1.0)
        : NSColor(calibratedRed: 0.39, green: 0.40, blue: 0.95, alpha: 1.0)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
    let ir = r - 9
    ctx.setFillColor(fill.cgColor)
    ctx.fillEllipse(in: CGRect(x: pt.x - ir, y: pt.y - ir, width: ir * 2, height: ir * 2))
}

// Border highlight ring
ctx.addPath(cardPath)
ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.16).cgColor)
ctx.setLineWidth(8)
ctx.strokePath()
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/icon_1024.png"
let pngData = rep.representation(using: .png, properties: [:])!
try! pngData.write(to: URL(fileURLWithPath: outPath))
