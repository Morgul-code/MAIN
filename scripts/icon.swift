import AppKit

let folder = URL(fileURLWithPath: ".build/MAIN.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let w = CGFloat(size * scale)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(w),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let transform = NSAffineTransform()
        transform.scale(by: w / 100)
        transform.concat()
        let square = NSBezierPath(roundedRect: NSRect(x: 8, y: 8, width: 84, height: 84), xRadius: 19, yRadius: 19)
        NSGradient(starting: NSColor(white: 0.045, alpha: 1), ending: NSColor(calibratedRed: 0.12, green: 0.19, blue: 0.21, alpha: 1))!.draw(in: square, angle: 90)
        NSColor(white: 0.35, alpha: 0.4).setStroke()
        square.stroke()
        for (index, alpha) in [0.26, 0.55, 1.0].enumerated() {
            let y = CGFloat(index * 7)
            let path = NSBezierPath()
            path.lineWidth = 4
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            path.move(to: NSPoint(x: 22, y: 29 + y))
            path.line(to: NSPoint(x: 36, y: 57 + y))
            path.line(to: NSPoint(x: 50, y: 36 + y))
            path.line(to: NSPoint(x: 64, y: 57 + y))
            path.line(to: NSPoint(x: 78, y: 29 + y))
            NSColor(calibratedRed: 0.51, green: 0.92, blue: 0.79, alpha: alpha).setStroke()
            path.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
    }
}
