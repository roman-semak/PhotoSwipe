// Генерує іконку застосунку: swift scripts/make-icon.swift <шлях до AppIcon.appiconset>
// Малює векторно в кожному розмірі (без масштабування растру).
import AppKit

let outDir = URL(filePath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.appiconset")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Картка-фото з полароїдною рамкою; центр (0,0), розмір w×h, після обертання.
func drawCard(_ ctx: CGContext, center: CGPoint, size: CGSize, angle: CGFloat, photo: Bool, alpha: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)

    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: color(0x1A0B4D, 0.35))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setFillColor(color(0xFFFFFF, alpha))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    if photo {
        // Фото: небо, сонце, гори. Знизу ширша полароїдна смуга.
        let inset: CGFloat = 26
        let photoRect = CGRect(x: rect.minX + inset, y: rect.minY + 96,
                               width: rect.width - 2 * inset, height: rect.height - 96 - inset)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: photoRect, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.clip()
        let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                             colors: [color(0x7FD3FF), color(0xFFD6A8)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: photoRect.maxY), end: CGPoint(x: 0, y: photoRect.minY), options: [])
        // сонце
        ctx.setFillColor(color(0xFFB627))
        let sun: CGFloat = 70
        ctx.fillEllipse(in: CGRect(x: photoRect.maxX - sun - 52, y: photoRect.maxY - sun - 50, width: sun, height: sun))
        // дальня гора
        ctx.setFillColor(color(0x36B5A0))
        ctx.move(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY))
        ctx.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.62, y: photoRect.minY + photoRect.height * 0.58))
        ctx.addLine(to: CGPoint(x: photoRect.maxX + 10, y: photoRect.minY + photoRect.height * 0.12))
        ctx.addLine(to: CGPoint(x: photoRect.maxX + 10, y: photoRect.minY))
        ctx.fillPath()
        // ближня гора
        ctx.setFillColor(color(0x1E8C7E))
        ctx.move(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY))
        ctx.addLine(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY + photoRect.height * 0.30))
        ctx.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.30, y: photoRect.minY + photoRect.height * 0.48))
        ctx.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.72, y: photoRect.minY))
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.restoreGState()
}

/// Сердечко в рожевому колі — «залишити / обране».
func drawHeartBadge(_ ctx: CGContext, center: CGPoint, radius: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 20, color: color(0x6B0F3A, 0.4))
    ctx.setFillColor(color(0xFF3B6B))
    ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    ctx.restoreGState()

    // Серце з двох дуг і вістря вниз.
    let s = radius * 0.56
    let heart = CGMutablePath()
    let bottom = CGPoint(x: center.x, y: center.y - s * 0.95)
    heart.move(to: bottom)
    heart.addCurve(to: CGPoint(x: center.x - s, y: center.y + s * 0.25),
                   control1: CGPoint(x: center.x - s * 0.55, y: center.y - s * 0.45),
                   control2: CGPoint(x: center.x - s, y: center.y - s * 0.15))
    heart.addArc(center: CGPoint(x: center.x - s * 0.5, y: center.y + s * 0.3), radius: s * 0.5,
                 startAngle: .pi * 1.05, endAngle: 0, clockwise: true)
    heart.addArc(center: CGPoint(x: center.x + s * 0.5, y: center.y + s * 0.3), radius: s * 0.5,
                 startAngle: .pi, endAngle: -.pi * 0.05, clockwise: true)
    heart.addCurve(to: bottom,
                   control1: CGPoint(x: center.x + s, y: center.y - s * 0.15),
                   control2: CGPoint(x: center.x + s * 0.55, y: center.y - s * 0.45))
    heart.closeSubpath()
    ctx.addPath(heart)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath()
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    ctx.interpolationQuality = .high

    // Тіло іконки за сіткою macOS: 824×824 у полотні 1024, з тінню.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.28))
    ctx.addPath(bodyPath)
    ctx.setFillColor(color(0x6A5CFF))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                        colors: [color(0x4FA3FF), color(0x6A5CFF), color(0xA34DFF)] as CFArray,
                        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    // м'який відблиск зверху
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 380, y: 860), startRadius: 0,
                           endCenter: CGPoint(x: 380, y: 860), endRadius: 520, options: [])

    // Стос: дві задні картки й верхня, «свайпнута» вправо.
    let card = CGSize(width: 420, height: 510)
    drawCard(ctx, center: CGPoint(x: 445, y: 500), size: card, angle: 14, photo: false, alpha: 0.45)
    drawCard(ctx, center: CGPoint(x: 470, y: 505), size: card, angle: 5, photo: false, alpha: 0.7)
    drawCard(ctx, center: CGPoint(x: 560, y: 520), size: card, angle: -9, photo: true, alpha: 1)
    ctx.restoreGState()

    drawHeartBadge(ctx, center: CGPoint(x: 735, y: 300), radius: 92)

    return rep.representation(using: .png, properties: [:])!
}

let entries: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for (points, scale) in entries {
    let pixels = points * scale
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try render(pixels: pixels).write(to: outDir.appending(path: name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: outDir.appending(path: "Contents.json"))
print("Іконку записано в \(outDir.path)")
