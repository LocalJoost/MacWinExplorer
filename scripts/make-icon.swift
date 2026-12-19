// Renders a Windows 11 style folder icon into an .iconset directory.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let r = NSRect(x: s * 0.08, y: s * 0.1, width: s * 0.84, height: s * 0.84)
    let w = r.width, h = r.height
    let x0 = r.minX, x1 = r.maxX, yb = r.minY + h * 0.08, yt = r.maxY - h * 0.08
    let rad = w * 0.06, tabW = w * 0.38, tabH = h * 0.1
    let back = NSBezierPath()
    back.move(to: NSPoint(x: x0, y: yb + rad)); back.line(to: NSPoint(x: x0, y: yt - rad))
    back.curve(to: NSPoint(x: x0 + rad, y: yt), controlPoint1: NSPoint(x: x0, y: yt), controlPoint2: NSPoint(x: x0, y: yt))
    back.line(to: NSPoint(x: x0 + tabW, y: yt)); back.line(to: NSPoint(x: x0 + tabW + w * 0.08, y: yt - tabH))
    back.line(to: NSPoint(x: x1 - rad, y: yt - tabH))
    back.curve(to: NSPoint(x: x1, y: yt - tabH - rad), controlPoint1: NSPoint(x: x1, y: yt - tabH), controlPoint2: NSPoint(x: x1, y: yt - tabH))
    back.line(to: NSPoint(x: x1, y: yb + rad))
    back.curve(to: NSPoint(x: x1 - rad, y: yb), controlPoint1: NSPoint(x: x1, y: yb), controlPoint2: NSPoint(x: x1, y: yb))
    back.line(to: NSPoint(x: x0 + rad, y: yb))
    back.curve(to: NSPoint(x: x0, y: yb + rad), controlPoint1: NSPoint(x: x0, y: yb), controlPoint2: NSPoint(x: x0, y: yb))
    NSColor(srgbRed: 0.88, green: 0.64, blue: 0.16, alpha: 1).setFill(); back.fill()
    NSColor.white.setFill(); NSRect(x: x0 + w * 0.08, y: yb + h * 0.1, width: w * 0.84, height: (yt - tabH - h * 0.03) - (yb + h * 0.1)).fill()
    let front = NSBezierPath(roundedRect: NSRect(x: x0, y: yb, width: w, height: (yt - tabH - h * 0.09) - yb), xRadius: rad, yRadius: rad)
    NSGradient(starting: NSColor(srgbRed: 1, green: 0.86, blue: 0.43, alpha: 1), ending: NSColor(srgbRed: 0.96, green: 0.74, blue: 0.23, alpha: 1))!.draw(in: front, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
