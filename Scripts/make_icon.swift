import AppKit

// 1024x1024 のアプリアイコン PNG を生成するスクリプト
// 使い方: swift Scripts/make_icon.swift Resources/icon_1024.png

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let side: CGFloat = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(side),
    pixelsHigh: Int(side),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed to create bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: side, height: side)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))

// macOS 風の角丸スクエア
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

// ドロップシャドウ
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor(white: 0, alpha: 0.28).cgColor)
NSColor(calibratedRed: 0.10, green: 0.40, blue: 0.94, alpha: 1).setFill()
shape.fill()
ctx.restoreGState()

// 本体グラデーション
shape.addClip()
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.34, green: 0.70, blue: 1.00, alpha: 1),
    NSColor(calibratedRed: 0.08, green: 0.36, blue: 0.92, alpha: 1),
])!
gradient.draw(in: shape, angle: -90)

// 上部のハイライト
let highlight = NSGradient(colors: [
    NSColor(white: 1, alpha: 0.30),
    NSColor(white: 1, alpha: 0.0),
])!
highlight.draw(in: NSRect(x: inset, y: side / 2, width: side - inset * 2, height: side / 2 - inset), angle: -90)

// 白い盾（SF Symbol）
let config = NSImage.SymbolConfiguration(pointSize: 440, weight: .semibold)
if let symbol = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)?
    .withSymbolConfiguration(config) {
    let sz = symbol.size
    let tinted = NSImage(size: sz)
    tinted.lockFocus()
    symbol.draw(in: NSRect(origin: .zero, size: sz))
    NSColor.white.set()
    NSRect(origin: .zero, size: sz).fill(using: .sourceAtop)
    tinted.unlockFocus()

    let dst = NSRect(
        x: (side - sz.width) / 2,
        y: (side - sz.height) / 2 - 4,
        width: sz.width,
        height: sz.height
    )
    tinted.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1)
}

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try data.write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(outputPath)")
