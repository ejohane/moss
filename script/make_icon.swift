// Render Moss's app icon and its alternative directions.
//
//   swift script/make_icon.swift
//
// Writes Resources/AppIcon/Moss.iconset (every size, drawn natively per pixel
// size), Resources/AppIcon/Moss.icns (via iconutil), Resources/AppIcon/Moss-1024.png,
// and previews of the alternatives in Resources/AppIcon/alternatives/.
// Default direction: "B · Letter" — a lowercase m in paper on moss green.
import AppKit
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let out = root.appendingPathComponent("Resources/AppIcon")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let moss = color(0x4F6B3A)
let paper = color(0xF8F7F3)
let stone = color(0xA9A79D)
let sand = color(0xECEAE2)

/// The macOS icon grid on a 1024 canvas: an 824 pt body, centered, ≈22.5% corner radius.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let radius: CGFloat = 185.4

func squircle() -> NSBezierPath { NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius) }

/// Fill the body with a gentle top-to-bottom lightness gradient and a soft drop shadow.
func drawBody(_ base: NSColor) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.28)
    shadow.shadowOffset = NSSize(width: 0, height: -10)
    shadow.shadowBlurRadius = 22
    shadow.set()
    base.setFill()
    squircle().fill()
    NSGraphicsContext.restoreGraphicsState()
    let top = base.blended(withFraction: 0.07, of: .white) ?? base
    let bottom = base.blended(withFraction: 0.06, of: .black) ?? base
    NSGradient(starting: bottom, ending: top)?.draw(in: squircle(), angle: 90)
    // Hairline inner edge so the light directions keep a shape on light Docks.
    NSGraphicsContext.saveGraphicsState()
    squircle().addClip()
    NSColor(white: 0, alpha: 0.08).setStroke()
    let edge = squircle(); edge.lineWidth = 3; edge.stroke()
    NSGraphicsContext.restoreGraphicsState()
}

/// B · Letter: lowercase "m", system semibold, optically centered on its x-height.
func drawLetter() {
    drawBody(moss)
    let font = NSFont.systemFont(ofSize: 540, weight: .semibold)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "m", attributes: [
        .font: font, .foregroundColor: paper,
    ]))
    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    // Center the inked glyph, then lift it ~1.5% so it reads centered (optical, not geometric).
    let x = body.midX - ink.width / 2 - ink.minX
    let y = body.midY - ink.height / 2 - ink.minY + body.height * 0.015
    context.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, context)
}

/// A · Stone: a grey stone on sand with a moss patch growing over its top.
func drawStone() {
    drawBody(sand)
    let pebble = NSBezierPath(ovalIn: NSRect(x: 232, y: 300, width: 560, height: 400))
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(white: 0, alpha: 0.18)
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.shadowBlurRadius = 18
    shadow.set()
    stone.setFill(); pebble.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    pebble.addClip()
    let patch = NSBezierPath()
    patch.move(to: NSPoint(x: 200, y: 560))
    patch.curve(to: NSPoint(x: 470, y: 600), controlPoint1: NSPoint(x: 300, y: 620), controlPoint2: NSPoint(x: 380, y: 560))
    patch.curve(to: NSPoint(x: 700, y: 640), controlPoint1: NSPoint(x: 560, y: 640), controlPoint2: NSPoint(x: 620, y: 600))
    patch.curve(to: NSPoint(x: 820, y: 600), controlPoint1: NSPoint(x: 760, y: 670), controlPoint2: NSPoint(x: 800, y: 640))
    patch.line(to: NSPoint(x: 820, y: 760))
    patch.line(to: NSPoint(x: 200, y: 760))
    patch.close()
    moss.setFill(); patch.fill()
    NSGraphicsContext.restoreGraphicsState()
}

/// C · Growth: an even grid of moss dots on paper that grows from the lower left.
func drawGrowth() {
    drawBody(paper)
    moss.setFill()
    let columns = 6, pitch: CGFloat = 108
    let first = NSPoint(x: body.midX - pitch * CGFloat(columns - 1) / 2, y: body.midY - pitch * CGFloat(columns - 1) / 2)
    for row in 0..<columns {
        for column in 0..<columns {
            // 0 at the lower-left corner, 1 at the upper-right.
            let reach = CGFloat(row + column) / CGFloat(2 * (columns - 1))
            let diameter = 92 * (1 - reach) + 10
            guard reach < 0.86 else { continue }
            let center = NSPoint(x: first.x + CGFloat(column) * pitch, y: first.y + CGFloat(row) * pitch)
            NSBezierPath(ovalIn: NSRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                        width: diameter, height: diameter)).fill()
        }
    }
}

func render(_ pixels: Int, _ draw: () -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = out.appendingPathComponent("Moss.iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
try fm.createDirectory(at: out.appendingPathComponent("alternatives"), withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
    try render(points, drawLetter).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(points * 2, drawLetter).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try render(1024, drawLetter).write(to: out.appendingPathComponent("Moss-1024.png"))
try render(1024, drawStone).write(to: out.appendingPathComponent("alternatives/A-Stone-1024.png"))
try render(1024, drawLetter).write(to: out.appendingPathComponent("alternatives/B-Letter-1024.png"))
try render(1024, drawGrowth).write(to: out.appendingPathComponent("alternatives/C-Growth-1024.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", out.appendingPathComponent("Moss.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(out.appendingPathComponent("Moss.icns").path)")
