// Draws Slim's icon in every size macOS wants. Usage: swift make-icon.swift <folder>.iconset
import AppKit
import CoreGraphics
import Foundation

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // The blue tile.
    let inset = s * 0.1
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
    ctx.clip()
    let colors = [CGColor(srgbRed: 0.16, green: 0.50, blue: 0.93, alpha: 1), CGColor(srgbRed: 0.05, green: 0.23, blue: 0.58, alpha: 1)] as CFArray
    ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!,
                           start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    ctx.restoreGState()
    // A white page.
    let pw = tile.width * 0.52, ph = tile.height * 0.66
    let page = CGRect(x: tile.midX - pw / 2, y: tile.midY - ph / 2, width: pw, height: ph)
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: page, cornerWidth: pw * 0.1, cornerHeight: pw * 0.1, transform: nil))
    ctx.fillPath()
    // Two arrows squeezing towards the middle of the page.
    ctx.setFillColor(CGColor(srgbRed: 0.07, green: 0.31, blue: 0.70, alpha: 1))
    let half = pw * 0.27, head = ph * 0.19, stem = ph * 0.15, gap = ph * 0.045
    for dir in [CGFloat(1), -1] {
        let tip = CGPoint(x: page.midX, y: page.midY + dir * gap)
        let base = tip.y + dir * head
        ctx.move(to: tip)
        ctx.addLine(to: CGPoint(x: tip.x - half, y: base))
        ctx.addLine(to: CGPoint(x: tip.x + half, y: base))
        ctx.closePath()
        ctx.fillPath()
        let far = base + dir * stem
        ctx.fill(CGRect(x: tip.x - half * 0.32, y: min(base, far), width: half * 0.64, height: stem))
    }
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let sizes = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64), ("icon_128x128", 128),
             ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
for (name, px) in sizes { try draw(px).write(to: out.appendingPathComponent(name + ".png")) }
