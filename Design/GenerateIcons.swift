import AppKit
import CoreGraphics

// Editable, deterministic vector artwork. No generated-image service, fonts,
// third-party assets or packages are required to reproduce these icons.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let resources = root.appendingPathComponent("Resources", isDirectory: true)
let output = root.appendingPathComponent("build/icons", isDirectory: true)
let iconset = output.appendingPathComponent("FangCun.iconset", isDirectory: true)
let fileManager = FileManager.default
try fileManager.createDirectory(at: resources, withIntermediateDirectories: true)
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func roundRect(_ rectangle: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rectangle, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func bitmap(width: Int, height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func writePNG(_ context: CGContext, to url: URL) throws {
    let image = context.makeImage()!
    let representation = NSBitmapImageRep(cgImage: image)
    try representation.representation(using: .png, properties: [:])!.write(to: url)
}

func ribbon(_ first: Bool) -> CGPath {
    let path = CGMutablePath()
    if first {
        path.move(to: CGPoint(x: 632, y: 298))
        path.addLine(to: CGPoint(x: 394, y: 298))
        path.addQuadCurve(to: CGPoint(x: 298, y: 394), control: CGPoint(x: 298, y: 298))
        path.addLine(to: CGPoint(x: 298, y: 632))
    } else {
        path.move(to: CGPoint(x: 392, y: 726))
        path.addLine(to: CGPoint(x: 630, y: 726))
        path.addQuadCurve(to: CGPoint(x: 726, y: 630), control: CGPoint(x: 726, y: 726))
        path.addLine(to: CGPoint(x: 726, y: 392))
    }
    return path.copy(strokingWithWidth: 108, lineCap: .round, lineJoin: .round, miterLimit: 1)
}

func fillGradient(_ path: CGPath, in context: CGContext, colors: [CGColor], start: CGPoint, end: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func drawAppIcon(in context: CGContext, size: CGFloat) {
    context.saveGState()
    context.scaleBy(x: size / 1024, y: size / 1024)
    context.translateBy(x: 0, y: 1024)
    context.scaleBy(x: 1, y: -1)
    let face = roundRect(CGRect(x: 96, y: 80, width: 832, height: 832), radius: 184)
    if size >= 64 {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 14), blur: 28, color: color(0x203269, alpha: 0.22))
        context.setFillColor(color(0x4158CF))
        context.addPath(face)
        context.fillPath()
        context.restoreGState()
    }
    fillGradient(face, in: context,
        colors: [color(0x7775F0), color(0x4B63DE), color(0x25439B)],
        start: CGPoint(x: 180, y: 80), end: CGPoint(x: 820, y: 940))
    if size >= 64 {
        let rim = roundRect(CGRect(x: 97.5, y: 81.5, width: 829, height: 829), radius: 182.5)
            .copy(strokingWithWidth: 3, lineCap: .round, lineJoin: .round, miterLimit: 1)
        fillGradient(rim, in: context, colors: [color(0xFFFFFF, alpha: 0.45), color(0xFFFFFF, alpha: 0.05)],
                     start: CGPoint(x: 512, y: 80), end: CGPoint(x: 512, y: 912))
    }
    context.translateBy(x: 512, y: 496)
    context.rotate(by: -.pi / 14)
    context.translateBy(x: -512, y: -512)
    for first in [false, true] {
        let path = ribbon(first)
        if size >= 64 {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: 12), blur: 18, color: color(0x122A76, alpha: 0.3))
            context.setFillColor(color(0xDDEAFF))
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }
        fillGradient(path, in: context,
            colors: first ? [color(0xFFFFFF), color(0xEAF4FF)] : [color(0x9EAAFF), color(0xADFAF5)],
            start: CGPoint(x: 280, y: 280), end: CGPoint(x: 760, y: 760))
    }
    context.restoreGState()
}

func drawMenuMark(in context: CGContext, size: CGFloat, tint: CGColor = color(0x000000)) {
    context.saveGState()
    context.scaleBy(x: size / 18, y: size / 18)
    context.translateBy(x: 0, y: 18)
    context.scaleBy(x: 1, y: -1)
    context.translateBy(x: 9, y: 9)
    context.rotate(by: -.pi / 14)
    context.translateBy(x: -9, y: -9)
    context.setStrokeColor(tint)
    context.setLineWidth(2.1)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 11.5, y: 3.3))
    context.addLine(to: CGPoint(x: 6.0, y: 3.3))
    context.addQuadCurve(to: CGPoint(x: 3.3, y: 6.0), control: CGPoint(x: 3.3, y: 3.3))
    context.addLine(to: CGPoint(x: 3.3, y: 11.5))
    context.move(to: CGPoint(x: 6.5, y: 14.7))
    context.addLine(to: CGPoint(x: 12.0, y: 14.7))
    context.addQuadCurve(to: CGPoint(x: 14.7, y: 12.0), control: CGPoint(x: 14.7, y: 14.7))
    context.addLine(to: CGPoint(x: 14.7, y: 6.5))
    context.strokePath()
    context.restoreGState()
}

// Render each size from paths, avoiding blurry downsampling at Finder sizes.
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = bitmap(width: pixels, height: pixels)
        drawAppIcon(in: context, size: CGFloat(pixels))
        let suffix = scale == 1 ? "" : "@2x"
        try writePNG(context, to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
let master = bitmap(width: 1024, height: 1024)
drawAppIcon(in: master, size: 1024)
try writePNG(master, to: resources.appendingPathComponent("AppIcon.png"))

// Resolution-independent PDF template, black strokes on true transparency.
let pdf = NSMutableData()
var mediaBox = CGRect(x: 0, y: 0, width: 18, height: 18)
let consumer = CGDataConsumer(data: pdf)!
let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)!
pdfContext.beginPDFPage(nil)
drawMenuMark(in: pdfContext, size: 18)
pdfContext.endPDFPage()
pdfContext.closePDF()
try (pdf as Data).write(to: resources.appendingPathComponent("MenuBarIcon.pdf"))
for scale in [1, 2] {
    let context = bitmap(width: 18 * scale, height: 18 * scale)
    drawMenuMark(in: context, size: CGFloat(18 * scale))
    try writePNG(context, to: resources.appendingPathComponent(scale == 1 ? "MenuBarIcon.png" : "MenuBarIcon@2x.png"))
}

// A compact presentation board is also a visual QA of the small-size variants.
let board = bitmap(width: 1400, height: 900)
board.setFillColor(color(0xF4F6F7))
board.fill(CGRect(x: 0, y: 0, width: 1400, height: 900))
board.saveGState()
board.translateBy(x: 70, y: 200)
drawAppIcon(in: board, size: 600)
board.restoreGState()

func text(_ value: String, x: CGFloat, y: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, tint: UInt32 = 0x193743) {
    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = NSGraphicsContext(cgContext: board, flipped: false)
    (value as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor(cgColor: color(tint))!
    ])
    NSGraphicsContext.current = previous
}
text("方寸", x: 110, y: 135, size: 46, weight: .semibold)
text("轻盈的折面，流动的秩序。", x: 112, y: 98, size: 21, tint: 0x647882)
text("菜单栏图标", x: 790, y: 740, size: 25, weight: .medium)
text("双折光环 · 单色模板", x: 790, y: 705, size: 18, tint: 0x647882)

for (index, dark) in [false, true].enumerated() {
    let y: CGFloat = index == 0 ? 565 : 435
    board.setFillColor(color(dark ? 0x20323D : 0xFFFFFF))
    board.addPath(roundRect(CGRect(x: 790, y: y, width: 465, height: 90), radius: 18))
    board.fillPath()
    for (x, size) in [(CGFloat(825), CGFloat(54)), (CGFloat(950), CGFloat(36)), (CGFloat(1060), CGFloat(18))] {
        board.saveGState()
        board.translateBy(x: x, y: y + (90 - size) / 2)
        drawMenuMark(in: board, size: size, tint: color(dark ? 0xFFFFFF : 0x172733))
        board.restoreGState()
    }
    for (label, x) in [("3×", CGFloat(841)), ("2×", CGFloat(957)), ("1×", CGFloat(1059))] {
        text(label, x: x, y: y - 30, size: 15, tint: 0x647882)
    }
}
text("应用图标 · 小尺寸", x: 790, y: 330, size: 23, weight: .medium)
for (x, size) in [(CGFloat(790), CGFloat(128)), (CGFloat(955), CGFloat(64)), (CGFloat(1080), CGFloat(32)), (CGFloat(1170), CGFloat(16))] {
    board.saveGState()
    board.translateBy(x: x, y: 170 + (128 - size) / 2)
    drawAppIcon(in: board, size: size)
    board.restoreGState()
    text("\(Int(size))", x: x + size / 2 - 12, y: 135, size: 15, tint: 0x647882)
}
try writePNG(board, to: resources.appendingPathComponent("IconPreview.png"))
print("Generated app PNG/iconset, menu PDF/PNGs and preview board.")
