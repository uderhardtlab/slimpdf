// Draws Slim's icon in every size macOS wants. Usage: swift make-icon.swift <folder>.iconset
// The picture: an hourglass on a teal tile. One page that says "PDF" goes in wide at the top, is squeezed
// through the waist and comes out smaller. A rope is wrapped twice around the waist.
import AppKit
import CoreGraphics
import CoreText
import Foundation

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}
let teal = rgb(0x0F766E), cream = rgb(0xFDF6E3), white = rgb(0xFFFFFF), ink = rgb(0x2F4858)
let rope = rgb(0xE2725B), ropeDark = rgb(0x8F3B2A)

// All shapes are given on a 260 x 260 drawing board whose top left corner is (120, 20), y pointing down.
func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

let glass: CGPath = {
    let m = CGMutablePath()
    m.move(to: p(176, 48))
    m.addCurve(to: p(238, 150), control1: p(176, 114), control2: p(238, 128))
    m.addCurve(to: p(176, 252), control1: p(238, 172), control2: p(176, 186))
    m.addLine(to: p(324, 252))
    m.addCurve(to: p(262, 150), control1: p(324, 186), control2: p(262, 172))
    m.addCurve(to: p(324, 48), control1: p(262, 128), control2: p(324, 114))
    m.closeSubpath()
    return m
}()

let page: CGPath = {
    let m = CGMutablePath()
    m.move(to: p(208, 58))
    m.addLine(to: p(292, 58))
    m.addLine(to: p(292, 104))
    m.addCurve(to: p(255, 150), control1: p(292, 126), control2: p(255, 134))
    m.addCurve(to: p(272, 192), control1: p(255, 166), control2: p(272, 174))
    m.addLine(to: p(272, 238))
    m.addLine(to: p(228, 238))
    m.addLine(to: p(228, 192))
    m.addCurve(to: p(245, 150), control1: p(228, 174), control2: p(245, 166))
    m.addCurve(to: p(208, 104), control1: p(245, 134), control2: p(208, 126))
    m.closeSubpath()
    return m
}()

/// Two turns around the waist; each turn runs on into a short end that hangs down.
let ropeLine: CGPath = {
    let m = CGMutablePath()
    m.move(to: p(268, 141))
    m.addQuadCurve(to: p(232, 145), control: p(250, 150))
    m.addCurve(to: p(206, 158), control1: p(220, 143), control2: p(210, 147))
    m.addCurve(to: p(203, 176), control1: p(204, 164), control2: p(205, 170))
    m.move(to: p(232, 158))
    m.addQuadCurve(to: p(268, 155), control: p(250, 164))
    m.addCurve(to: p(294, 166), control1: p(280, 151), control2: p(290, 156))
    m.addCurve(to: p(297, 184), control1: p(296, 172), control2: p(295, 178))
    return m
}()

/// The dark binding band near each rope end.
let bands: CGPath = {
    let m = CGMutablePath()
    m.move(to: p(199, 168.5)); m.addLine(to: p(209, 170.5))
    m.move(to: p(291, 176.5)); m.addLine(to: p(301, 178.5))
    return m
}()

func write(_ text: String, size: CGFloat, centre: CGPoint, in ctx: CGContext) {
    let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)!
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .kern: size * 0.03]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    // The board's y axis points down; flip the letters back upright.
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.textPosition = CGPoint(x: centre.x - CGFloat(width) / 2, y: centre.y)
    CTLineDraw(line, ctx)
}

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Put the drawing board on the tile: 10 percent margin all round, y pointing down.
    let inset = s * 0.1, k = (s - 2 * inset) / 260
    ctx.translateBy(x: inset, y: s - inset)
    ctx.scaleBy(x: k, y: -k)
    ctx.translateBy(x: -120, y: -20)
    let fine = px >= 128   // tiny sizes drop the detail that would only turn to mush

    ctx.setFillColor(teal)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 120, y: 20, width: 260, height: 260), cornerWidth: 58, cornerHeight: 58, transform: nil))
    ctx.fillPath()

    ctx.setFillColor(cream)
    ctx.addPath(glass)
    ctx.fillPath()

    ctx.setFillColor(white)
    ctx.addPath(page)
    ctx.fillPath()
    ctx.setStrokeColor(ink)
    ctx.setLineWidth(fine ? 2.5 : 4)
    ctx.setLineJoin(.round)
    ctx.addPath(page)
    ctx.strokePath()

    write("PDF", size: 32, centre: p(250, 96), in: ctx)
    if px >= 64 { write("PDF", size: 15, centre: p(250, 222), in: ctx) }

    ctx.setLineCap(.round)
    ctx.setStrokeColor(ropeDark)
    ctx.setLineWidth(fine ? 12 : 14)
    ctx.addPath(ropeLine)
    ctx.strokePath()
    ctx.setStrokeColor(rope)
    ctx.setLineWidth(fine ? 8.5 : 10)
    ctx.addPath(ropeLine)
    ctx.strokePath()
    if fine {
        // Twist marks along the rope, then the binding bands.
        ctx.saveGState()
        ctx.setLineCap(.butt)
        ctx.setStrokeColor(ropeDark.copy(alpha: 0.7)!)
        ctx.setLineWidth(7)
        ctx.setLineDash(phase: 0, lengths: [1.6, 6.4])
        ctx.addPath(ropeLine)
        ctx.strokePath()
        ctx.restoreGState()
        ctx.setStrokeColor(ropeDark)
        ctx.setLineWidth(5)
        ctx.addPath(bands)
        ctx.strokePath()
    }
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let sizes = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
             ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
for (name, px) in sizes { try draw(px).write(to: out.appendingPathComponent(name + ".png")) }
