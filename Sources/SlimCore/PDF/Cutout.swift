import CoreGraphics
import Foundation

/// A see-through picture as PDFs store it: opaque colour, plus a separate mask that says how much of each
/// pixel shows. Where the mask hides a pixel, the colour can be anything, and it is often black.
/// When such a picture gets fewer pixels, or becomes a JPEG, that hidden colour must not leak into the pixels
/// that show: it draws a dark rim around every shape (docs/findings.md, "PDFs that Slim gave up on").
enum Cutout {
    struct Result {
        /// The colour at the asked size, in the picture's own colour space. Hidden pixels carry the colour of the
        /// nearest pixels that show, so no edge is left for a resize or a JPEG to smear.
        let colour: CGImage
        /// The mask at the asked size, 8-bit grey, white where the picture shows.
        let mask: CGImage
    }

    /// `colour` is opaque RGB or grey. `mask` is grey and may have another pixel size.
    static func remake(colour: CGImage, mask: CGImage, size: CGSize) -> Result? {
        let w = colour.width, h = colour.height, tw = Int(size.width), th = Int(size.height)
        guard w > 0, h > 0, tw > 0, th > 0, let space = colour.colorSpace, space.supportsOutput else { return nil }
        let grey = space.model == .monochrome
        guard grey || space.model == .rgb else { return nil }
        guard var px = numbers(of: colour, grey: grey, space: space), var cover = greyNumbers(of: mask, width: w, height: h) else { return nil }

        if tw != w || th != h {
            // Resize colour and mask as one picture, every colour weighted by how much of it shows.
            guard let small = weightedResize(px, cover, w, h, to: tw, th) else { return nil }
            px = small.px
            cover = small.cover
        }
        spread(&px, cover, tw, th)

        let maskSpace = CGColorSpaceCreateDeviceGray()
        guard let maskImage = image(cover, tw, th, bytesPerPixel: 1, space: maskSpace, info: CGImageAlphaInfo.none.rawValue) else { return nil }
        let colourImage: CGImage?
        if grey {
            var plane = [UInt8](repeating: 0, count: tw * th)
            for i in 0..<(tw * th) { plane[i] = px[i * 4] }
            colourImage = image(plane, tw, th, bytesPerPixel: 1, space: space, info: CGImageAlphaInfo.none.rawValue)
        } else {
            for i in 0..<(tw * th) { px[i * 4 + 3] = 255 }
            colourImage = image(px, tw, th, bytesPerPixel: 4, space: space, info: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
        guard let colourImage else { return nil }
        return Result(colour: colourImage, mask: maskImage)
    }

    /// Colours are passed on from pixels whose mask value is at least this (12 percent), when the picture has any.
    /// Below it a pixel keeps its own colour, since it does show, but is not trusted as a source: after a resize,
    /// and in files whose writer worked with weighted colours, the colour of a pixel that barely shows is often off.
    static let passesColourOnFrom: UInt8 = 32

    /// Gives every hidden pixel the colour of the well-showing pixels nearest to it, working outwards from them.
    /// A pixel that shows at all keeps its own colour. `px` holds 4 bytes per pixel; only the first three are colour.
    static func spread(_ px: inout [UInt8], _ cover: [UInt8], _ w: Int, _ h: Int) {
        let n = w * h
        var hidden = 0, strong = 0
        for i in 0..<n { if cover[i] == 0 { hidden += 1 } else if cover[i] >= passesColourOnFrom { strong += 1 } }
        guard hidden > 0, hidden < n else { return }
        let floor: UInt8 = strong > 0 ? passesColourOnFrom : 1
        var known = [Bool](repeating: false, count: n)
        // Faint pixels are passed over like hidden ones, and get their own colour back at the end.
        var faint: [(at: Int, r: UInt8, g: UInt8, b: UInt8)] = []
        for i in 0..<n {
            if cover[i] >= floor { known[i] = true } else if cover[i] > 0 { faint.append((i, px[i * 4], px[i * 4 + 1], px[i * 4 + 2])) }
        }
        defer { for f in faint { px[f.at * 4] = f.r; px[f.at * 4 + 1] = f.g; px[f.at * 4 + 2] = f.b } }
        var queued = [Bool](repeating: false, count: n)
        var frontier: [Int] = []
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                if known[i] { continue }
                if (x > 0 && known[i - 1]) || (x < w - 1 && known[i + 1]) || (y > 0 && known[i - w]) || (y < h - 1 && known[i + w]) {
                    frontier.append(i); queued[i] = true
                }
            }
        }
        var values: [UInt8] = []
        while !frontier.isEmpty {
            // A ring takes its colours from what was known before the ring, so it does not feed on itself.
            values.removeAll(keepingCapacity: true)
            for i in frontier {
                let x = i % w, y = i / w
                var r = 0, g = 0, b = 0, count = 0
                for dy in -1...1 {
                    let yy = y + dy
                    if yy < 0 || yy >= h { continue }
                    for dx in -1...1 {
                        let xx = x + dx
                        if xx < 0 || xx >= w { continue }
                        let j = yy * w + xx
                        if known[j] { r += Int(px[j * 4]); g += Int(px[j * 4 + 1]); b += Int(px[j * 4 + 2]); count += 1 }
                    }
                }
                values.append(UInt8((r + count / 2) / max(1, count))); values.append(UInt8((g + count / 2) / max(1, count))); values.append(UInt8((b + count / 2) / max(1, count)))
            }
            for (k, i) in frontier.enumerated() { px[i * 4] = values[k * 3]; px[i * 4 + 1] = values[k * 3 + 1]; px[i * 4 + 2] = values[k * 3 + 2] }
            for i in frontier { known[i] = true }
            var next: [Int] = []
            for i in frontier {
                let x = i % w, y = i / w
                if x > 0, !known[i - 1], !queued[i - 1] { queued[i - 1] = true; next.append(i - 1) }
                if x < w - 1, !known[i + 1], !queued[i + 1] { queued[i + 1] = true; next.append(i + 1) }
                if y > 0, !known[i - w], !queued[i - w] { queued[i - w] = true; next.append(i - w) }
                if y < h - 1, !known[i + w], !queued[i + w] { queued[i + w] = true; next.append(i + w) }
            }
            frontier = next
        }
    }

    /// What shows of a see-through picture on a plain ground: its own numbers, mixed with `ground` by the mask.
    static func shown(_ image: CGImage, through mask: CGImage, on ground: UInt8) -> CGImage? {
        guard let space = image.colorSpace, space.supportsOutput else { return nil }
        let grey = space.model == .monochrome
        guard grey || space.model == .rgb, let px = numbers(of: image, grey: grey, space: space),
              let cover = greyNumbers(of: mask, width: image.width, height: image.height) else { return nil }
        return onGround(px, cover, ground, image.width, image.height, grey: grey, space: space)
    }

    /// How alike two versions of a see-through picture look: compared as they show on white and on black, and the
    /// lower score counts. What the mask hides cannot be seen, so it must neither spoil the verdict nor sweeten it.
    /// Both are read as plain numbers, the way the PDF will read them. Zero when they cannot be laid over each other.
    static func likeness(_ a: CGImage, _ b: CGImage, through mask: CGImage) -> Similarity {
        let none = Similarity(mean: 0, worst: 0)
        let w = a.width, h = a.height
        guard w > 0, h > 0, b.width == w, b.height == h, let sa = a.colorSpace, let sb = b.colorSpace, sa.supportsOutput, sb.supportsOutput else { return none }
        let grey = sa.model == .monochrome
        guard grey || sa.model == .rgb, grey == (sb.model == .monochrome), grey || sb.model == .rgb,
              let pa = numbers(of: a, grey: grey, space: sa), let pb = numbers(of: b, grey: grey, space: sb),
              let cover = greyNumbers(of: mask, width: w, height: h) else { return none }
        // Only regions where something shows take part, so large hidden areas do not lift the average.
        let across = w + 1
        var showing = [Int32](repeating: 0, count: across * (h + 1))
        for y in 0..<h {
            var row: Int32 = 0
            for x in 0..<w {
                if cover[y * w + x] > 0 { row += 1 }
                showing[(y + 1) * across + x + 1] = showing[y * across + x + 1] + row
            }
        }
        let counts: (Int, Int, Int, Int) -> Bool = { x, y, ww, wh in
            showing[(y + wh) * across + x + ww] - showing[y * across + x + ww] - showing[(y + wh) * across + x] + showing[y * across + x] > 0
        }
        var mean = 1.0, worst = 1.0
        for ground: UInt8 in [255, 0] {
            guard let x = onGround(pa, cover, ground, w, h, grey: grey, space: sa), let y = onGround(pb, cover, ground, w, h, grey: grey, space: sa) else { return none }
            let s = QualityGuard.compare(x, y, counts: counts)
            mean = min(mean, s.mean); worst = min(worst, s.worst)
        }
        return Similarity(mean: mean, worst: worst)
    }

    private static func onGround(_ px: [UInt8], _ cover: [UInt8], _ ground: UInt8, _ w: Int, _ h: Int, grey: Bool, space: CGColorSpace) -> CGImage? {
        let g = Int(ground)
        func mix(_ c: UInt8, _ a: Int) -> UInt8 { UInt8((Int(c) * a + g * (255 - a) + 127) / 255) }
        if grey {
            var plane = [UInt8](repeating: 0, count: w * h)
            for i in 0..<(w * h) { plane[i] = mix(px[i * 4], Int(cover[i])) }
            return image(plane, w, h, bytesPerPixel: 1, space: space, info: CGImageAlphaInfo.none.rawValue)
        }
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = Int(cover[i]), o = i * 4
            out[o] = mix(px[o], a); out[o + 1] = mix(px[o + 1], a); out[o + 2] = mix(px[o + 2], a)
        }
        return image(out, w, h, bytesPerPixel: 4, space: space, info: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    /// The picture's own numbers, 4 bytes per pixel (grey repeated three times). No colour conversion takes place.
    private static func numbers(of image: CGImage, grey: Bool, space: CGColorSpace) -> [UInt8]? {
        let w = image.width, h = image.height
        if grey {
            guard let plane = draw(image, w, h, bytesPerPixel: 1, space: space, info: CGImageAlphaInfo.none.rawValue, copy: true) else { return nil }
            var out = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<(w * h) { out[i * 4] = plane[i]; out[i * 4 + 1] = plane[i]; out[i * 4 + 2] = plane[i] }
            return out
        }
        return draw(image, w, h, bytesPerPixel: 4, space: space, info: CGImageAlphaInfo.noneSkipLast.rawValue, copy: true)
    }

    /// The mask as plain numbers, one byte per pixel, at the given size.
    private static func greyNumbers(of mask: CGImage, width: Int, height: Int) -> [UInt8]? {
        var space = CGColorSpaceCreateDeviceGray()
        if let own = mask.colorSpace, own.model == .monochrome, own.supportsOutput { space = own }
        return draw(mask, width, height, bytesPerPixel: 1, space: space, info: CGImageAlphaInfo.none.rawValue, copy: true)
    }

    /// Resizes colour and mask together. Each colour is weighted by its mask value first, so hidden pixels add
    /// nothing, and the weight is divided out again afterwards. The sums are kept at 16 bits: at 8 bits a pixel
    /// that barely shows would come back with a visibly wrong colour, and that colour is what the hidden pixels
    /// next to it inherit.
    private static func weightedResize(_ px: [UInt8], _ cover: [UInt8], _ w: Int, _ h: Int, to tw: Int, _ th: Int) -> (px: [UInt8], cover: [UInt8])? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        // Full scale is half of what 16 bits hold. Next to a hard edge the resize overshoots by a few percent, and a
        // sum cut off at the top would come back as a wrong colour. Colour and mask use the same scale, so it cancels out.
        var wide = Data(count: w * h * 8)
        wide.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt16.self)
            for i in 0..<(w * h) {
                let a = Int(cover[i]), o = i * 4
                p[o] = UInt16((Int(px[o]) * a + 1) >> 1); p[o + 1] = UInt16((Int(px[o + 1]) * a + 1) >> 1)
                p[o + 2] = UInt16((Int(px[o + 2]) * a + 1) >> 1); p[o + 3] = UInt16((a * 255 + 1) >> 1)
            }
        }
        guard let provider = CGDataProvider(data: wide as CFData),
              let source = CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: w * 8, space: srgb, bitmapInfo: CGBitmapInfo(rawValue: info),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        var sums = [UInt16](repeating: 0, count: tw * th * 4)
        let drawn: Bool = sums.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: tw, height: th, bitsPerComponent: 16, bytesPerRow: tw * 8, space: srgb, bitmapInfo: info) else { return false }
            ctx.interpolationQuality = .high
            ctx.setBlendMode(.copy)
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: tw, height: th))
            return true
        }
        guard drawn else { return nil }
        var small = [UInt8](repeating: 0, count: tw * th * 4), smallCover = [UInt8](repeating: 0, count: tw * th)
        for i in 0..<(tw * th) {
            let o = i * 4, a = Int(sums[o + 3]), a8 = min(255, (2 * a + 127) / 255)
            smallCover[i] = UInt8(a8)
            small[o + 3] = 255
            if a8 > 0 {
                small[o] = UInt8(min(255, (Int(sums[o]) * 255 + a / 2) / a)); small[o + 1] = UInt8(min(255, (Int(sums[o + 1]) * 255 + a / 2) / a))
                small[o + 2] = UInt8(min(255, (Int(sums[o + 2]) * 255 + a / 2) / a))
            }
        }
        return (small, smallCover)
    }

    private static func draw(_ image: CGImage, _ w: Int, _ h: Int, bytesPerPixel: Int, space: CGColorSpace, info: UInt32, copy: Bool) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: w * h * bytesPerPixel)
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * bytesPerPixel, space: space, bitmapInfo: info) else { return false }
            ctx.interpolationQuality = .high
            if copy { ctx.setBlendMode(.copy) }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }

    private static func image(_ bytes: [UInt8], _ w: Int, _ h: Int, bytesPerPixel: Int, space: CGColorSpace, info: UInt32) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8 * bytesPerPixel, bytesPerRow: w * bytesPerPixel, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
