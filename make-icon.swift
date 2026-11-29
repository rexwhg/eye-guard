// 生成 AppIcon.iconset（纯 AppKit 绘制，无外部素材）
// 用法: swift make-icon.swift <输出目录/AppIcon.iconset>

import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func drawIcon(_ px: Int) -> NSBitmapImageRep {
    let size = CGFloat(px)
    let img = NSImage(size: NSSize(width: size, height: size))
    img.lockFocus()

    // 背景：深蓝 → 墨绿 渐变，圆角接近 macOS 图标规范
    let inset = size * 0.03
    let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let bg = NSBezierPath(roundedRect: rect, xRadius: size * 0.215, yRadius: size * 0.215)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.07, green: 0.10, blue: 0.19, alpha: 1),
        NSColor(calibratedRed: 0.05, green: 0.33, blue: 0.31, alpha: 1),
    ])!
    grad.draw(in: bg, angle: -70)

    // 眼睛外轮廓
    let cx = size / 2, cy = size / 2
    let w = size * 0.60, h = size * 0.36
    let eye = NSBezierPath()
    eye.move(to: NSPoint(x: cx - w / 2, y: cy))
    eye.curve(to: NSPoint(x: cx + w / 2, y: cy),
              controlPoint1: NSPoint(x: cx - w * 0.20, y: cy + h * 0.62),
              controlPoint2: NSPoint(x: cx + w * 0.20, y: cy + h * 0.62))
    eye.curve(to: NSPoint(x: cx - w / 2, y: cy),
              controlPoint1: NSPoint(x: cx + w * 0.20, y: cy - h * 0.62),
              controlPoint2: NSPoint(x: cx - w * 0.20, y: cy - h * 0.62))
    NSColor(calibratedWhite: 1.0, alpha: 0.95).setStroke()
    eye.lineWidth = size * 0.045
    eye.lineJoinStyle = .round
    eye.stroke()

    // 虹膜
    let irisR = size * 0.125
    let iris = NSBezierPath(ovalIn: NSRect(x: cx - irisR, y: cy - irisR, width: irisR * 2, height: irisR * 2))
    NSColor(calibratedRed: 0.36, green: 0.93, blue: 0.78, alpha: 1).setFill()
    iris.fill()

    // 瞳孔 + 高光
    let pupilR = size * 0.055
    let pupil = NSBezierPath(ovalIn: NSRect(x: cx - pupilR, y: cy - pupilR, width: pupilR * 2, height: pupilR * 2))
    NSColor(calibratedRed: 0.04, green: 0.09, blue: 0.12, alpha: 1).setFill()
    pupil.fill()

    let glintR = size * 0.020
    let glint = NSBezierPath(ovalIn: NSRect(x: cx - irisR * 0.45, y: cy + irisR * 0.30,
                                            width: glintR * 2, height: glintR * 2))
    NSColor(calibratedWhite: 1.0, alpha: 0.9).setFill()
    glint.fill()

    img.unlockFocus()

    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    rep.size = NSSize(width: px, height: px)
    return rep
}

let variants: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]

for (name, px) in variants {
    let rep = drawIcon(px)
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: url)
    }
}
print("iconset written to \(outDir)")
