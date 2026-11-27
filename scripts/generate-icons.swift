import AppKit

/// 绘制共用的对话气泡与镂空 S，坐标以 100 点为基准。
func drawMark() {
    let bubble = NSBezierPath(roundedRect: NSRect(x: 12, y: 20, width: 76, height: 68), xRadius: 22, yRadius: 22)
    bubble.move(to: NSPoint(x: 31, y: 24))
    bubble.line(to: NSPoint(x: 27, y: 7))
    bubble.line(to: NSPoint(x: 51, y: 24))
    bubble.close()
    bubble.fill()

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current?.compositingOperation = .destinationOut
    let letter = NSBezierPath()
    letter.move(to: NSPoint(x: 64, y: 68))
    letter.curve(to: NSPoint(x: 36, y: 63), controlPoint1: NSPoint(x: 49, y: 78), controlPoint2: NSPoint(x: 30, y: 73))
    letter.curve(to: NSPoint(x: 64, y: 44), controlPoint1: NSPoint(x: 41, y: 54), controlPoint2: NSPoint(x: 64, y: 57))
    letter.curve(to: NSPoint(x: 35, y: 39), controlPoint1: NSPoint(x: 64, y: 30), controlPoint2: NSPoint(x: 45, y: 31))
    letter.lineWidth = 8
    letter.lineCapStyle = .round
    letter.stroke()
    NSGraphicsContext.restoreGraphicsState()
}

/// 输出指定像素尺寸的透明 PNG，应用与菜单栏使用同一个标识。
func writeIcon(size: Int, appIcon: Bool, to url: URL) throws {
    guard size > 0, url.isFileURL,
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw CocoaError(.fileWriteUnknown)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(size) / 100, y: CGFloat(size) / 100)
    if appIcon {
        NSColor(red: 0.12, green: 0.36, blue: 0.85, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 6.25, y: 6.25, width: 87.5, height: 87.5), xRadius: 19.5, yRadius: 19.5).fill()
        // 标识先独立合成，镂空 S 透出底色，不擦除应用底板。
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        context.cgContext.translateBy(x: 10, y: 12)
        context.cgContext.scaleBy(x: 0.8, y: 0.8)
        NSColor(red: 0.97, green: 0.98, blue: 1, alpha: 1).setFill()
    } else {
        NSColor.black.setFill()
    }
    drawMark()
    if appIcon { context.cgContext.endTransparencyLayer() }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: url)
}

let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let assets = project.appendingPathComponent("Assets")
let iconset = project.appendingPathComponent(".build/SayIt.iconset")
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try writeIcon(size: 256, appIcon: true, to: assets.appendingPathComponent("AppIcon.png"))
for size in [16, 32, 128, 256, 512] {
    try writeIcon(size: size, appIcon: true, to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try writeIcon(size: size * 2, appIcon: true, to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try writeIcon(size: 36, appIcon: false, to: assets.appendingPathComponent("MenuBarIcon.png"))
let converter = Process()
converter.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
converter.arguments = ["-c", "icns", iconset.path, "-o", assets.appendingPathComponent("AppIcon.icns").path]
try converter.run()
converter.waitUntilExit()
guard converter.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
