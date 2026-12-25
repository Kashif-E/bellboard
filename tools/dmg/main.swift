// Draws the picture behind the icons in the disk image: morning, an arrow, and everyone looking over the edge.
// Compiled with app/Sources/Buddies, so they are the app's own. Usage: background <file.png> <scale>
import AppKit

let scale = Int(CommandLine.arguments[2])!, wide = 640, tall = 400
let pixels = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: wide * scale, pixelsHigh: tall * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
pixels.size = NSSize(width: wide, height: tall)
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
let canvas = NSGraphicsContext.current!.cgContext
canvas.interpolationQuality = .none

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
NSGradient(colors: [color(0xfbdcb4), color(0xf4ead8), color(0xc9dfee)])!.draw(in: NSRect(x: 0, y: 0, width: wide, height: tall), angle: 90)

// The arrow, in squares of four like everything else here. The icons sit 215 from the bottom, in the middle.
color(0x3b3a42).withAlphaComponent(0.55).setFill()
let arrow = ["......#...", "......##..", "#########.", "##########", "#########.", "......##..", "......#..."]
for (y, row) in arrow.enumerated() {
    for (x, dot) in row.enumerated() where dot == "#" { NSRect(x: 300 + x * 4, y: 215 + (3 - y) * 4, width: 4, height: 4).fill() }
}

let row: [Buddy] = [.fox, .rabbit, .robot, .frog, .ghost, .dog, .cat, .bear]
for (at, buddy) in row.enumerated() {
    let waves = buddy == .ghost
    let pose = Pose(buddy: buddy, act: waves ? .wave : .rest, tick: waves ? 1 : 0, bust: true, closed: false, dark: false, zoom: 3 * scale)
    canvas.draw(pose.picture!, in: CGRect(x: 18 + at * 76, y: 0, width: 72, height: 60))
}
try! pixels.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]))
