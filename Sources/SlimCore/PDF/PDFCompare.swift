import CoreGraphics
import Foundation

/// Compares two PDFs by how their pages look. This is the safety net behind the per-picture check: it uses
/// Apple's renderer, not the engine that wrote the copy, so it sees the file the way Preview will show it.
public enum PDFCompare {
    /// Pages are compared at this many pixels per inch, unless a level asks for a look from further away
    /// (`LevelSettings.pageDPI`): a level that gives sharpness away must not be judged on sharpness.
    static let dpi = 150.0
    /// Apple's renderer takes shortcuts when it draws a picture much smaller than it is stored, and not the same
    /// ones for a JPEG as for a lossless picture: two files holding the same pixels can come out different
    /// (docs/findings.md, "PDFs that Slim gave up on"). So a page that does not match when drawn directly is drawn once
    /// more, several times larger, and averaged down. At the larger size the renderer has far less to shrink.
    /// That second drawing has a quirk of its own (it softens pictures stored below its resolution), so it is
    /// the second opinion, not the only one. Real damage shows in both drawings; a quirk shows in one.
    /// The larger drawing is made at this many pixels per inch or more, and at least twice the compared size.
    /// A page so large that this would take more than `maxLargerEdge` pixels (a poster) gets fewer: a drawing
    /// costs four bytes a pixel, and several pages are drawn at once.
    static let largerDrawingDPI = 300.0
    static let maxLargerEdge = 6000
    static func oversample(for dpi: Double, longSide: Int) -> Int {
        max(2, min(Int((largerDrawingDPI / dpi).rounded(.up)), maxLargerEdge / max(1, longSide)))
    }
    /// A directly drawn page that scores at least this needs no second drawing. Both numbers are above every
    /// limit a caller asks for, so the shortcut never changes a verdict.
    static let settled = Similarity(mean: 0.99, worst: 0.95)
    /// Longest side of a compared page, in pixels. Larger pages are compared at fewer pixels per inch.
    static let maxEdge = 3000.0
    static let maxPages = 12
    /// Pages are drawn on this many threads at most. Each one holds two large bitmaps.
    static let maxWorkers = 4

    /// Draws up to 12 evenly spread pages of both files and returns the lowest scores found.
    public static func compare(_ a: URL, _ b: URL) throws -> Similarity {
        guard let da = CGPDFDocument(a as CFURL), let db = CGPDFDocument(b as CFURL) else { throw SlimError.damaged }
        guard da.numberOfPages == db.numberOfPages else { throw SlimError.checkFailed("the page count changed") }
        var lowest = Similarity(mean: 1, worst: 1)
        for n in sampledPages(of: da.numberOfPages) {
            guard let s = score(da, db, page: n) else { return Similarity(mean: 0, worst: 0) }
            lowest = Similarity(mean: min(lowest.mean, s.mean), worst: min(lowest.worst, s.worst))
        }
        return lowest
    }

    /// How alike page `n` (counted from 1) looks in both files, once per way of drawing it: directly, and, unless
    /// that already settles it, larger and averaged down. nil when the page cannot be drawn.
    /// Both files are drawn at the pixel size of the page in `a`: the copy's page box may differ by a rounding hair.
    static func scores(_ a: CGPDFDocument, _ b: CGPDFDocument, page n: Int, dpi: Double = PDFCompare.dpi) -> [Similarity]? {
        guard let pa = a.page(at: n), let pb = b.page(at: n), let size = pixelSize(of: pa, dpi: dpi) else { return nil }
        func drawn(_ k: Int) -> Similarity? {
            guard let ia = render(pa, width: size.width, height: size.height, oversample: k),
                  let ib = render(pb, width: size.width, height: size.height, oversample: k) else { return nil }
            return QualityGuard.compare(ia, ib)
        }
        guard let direct = drawn(1) else { return nil }
        if direct.mean >= settled.mean && direct.worst >= settled.worst { return [direct] }
        guard let larger = drawn(oversample(for: dpi, longSide: max(size.width, size.height))) else { return [direct] }
        return [direct, larger]
    }

    /// One number pair for page `n`: the drawing in which the two files look most alike.
    static func score(_ a: CGPDFDocument, _ b: CGPDFDocument, page n: Int) -> Similarity? {
        scores(a, b, page: n)?.max { ($0.worst, $0.mean) < ($1.worst, $1.mean) }
    }

    /// Those of `pages` (counted from 1) whose look in `b` does not pass against `a`, in rising order.
    /// A page that cannot be drawn counts as failing.
    static func failingPages(_ a: URL, _ b: URL, pages: [Int], dpi: Double = PDFCompare.dpi, isCancelled: @Sendable () -> Bool = { false },
                             passes: @Sendable (Similarity) -> Bool) throws -> [Int] {
        guard let da = CGPDFDocument(a as CFURL), let db = CGPDFDocument(b as CFURL) else { throw SlimError.damaged }
        guard da.numberOfPages == db.numberOfPages else { throw SlimError.checkFailed("the page count changed") }
        let workers = max(1, min(maxWorkers, ProcessInfo.processInfo.activeProcessorCount, pages.count))
        let failing = Locked<[Int]>([])
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            // Every thread reads through documents of its own.
            guard let mine = CGPDFDocument(a as CFURL), let theirs = CGPDFDocument(b as CFURL) else {
                failing.update { $0.append(contentsOf: stride(from: worker, to: pages.count, by: workers).map { pages[$0] }) }
                return
            }
            for i in stride(from: worker, to: pages.count, by: workers) {
                if isCancelled() { return }
                let ok = autoreleasepool { scores(mine, theirs, page: pages[i], dpi: dpi)?.contains(where: passes) ?? false }
                if !ok { failing.update { $0.append(pages[i]) } }
            }
        }
        if isCancelled() { throw SlimError.cancelled }
        return failing.value.sorted()
    }

    /// Page numbers (from 1) to look at: all of them up to the limit, else that many spread from the first to the last.
    static func sampledPages(of count: Int, limit: Int = maxPages) -> [Int] {
        guard count > 0 else { return [] }
        if count <= limit { return Array(1...count) }
        var seen: Set<Int> = [], out: [Int] = []
        for i in 0..<limit {
            let n = 1 + Int((Double(i) * Double(count - 1) / Double(limit - 1)).rounded())
            if seen.insert(n).inserted { out.append(n) }
        }
        return out
    }

    /// The pixel size a page is compared at: 150 per inch unless told otherwise, at most 3000 on the long side.
    static func pixelSize(of page: CGPDFPage, dpi: Double = PDFCompare.dpi) -> (width: Int, height: Int)? {
        let size = shownSize(of: page)
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(dpi / 72, maxEdge / Double(max(size.width, size.height)))
        return (max(1, Int((Double(size.width) * scale).rounded(.up))), max(1, Int((Double(size.height) * scale).rounded(.up))))
    }

    /// One page on white at the size it is compared at, drawn directly.
    static func render(_ page: CGPDFPage) -> CGImage? {
        guard let size = pixelSize(of: page) else { return nil }
        return render(page, width: size.width, height: size.height, oversample: 1)
    }

    /// One page on white, `width` by `height` pixels: drawn `oversample` times larger and averaged down.
    static func render(_ page: CGPDFPage, width: Int, height: Int, oversample k: Int) -> CGImage? {
        let size = shownSize(of: page)
        guard size.width > 0, size.height > 0, width > 0, height > 0, k >= 1 else { return nil }
        let W = width * k, H = height * k
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!, info = CGImageAlphaInfo.noneSkipLast.rawValue
        var big = [UInt8](repeating: 0, count: W * H * 4)
        let drawn: Bool = big.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: srgb, bitmapInfo: info) else { return false }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: CGFloat(W) / size.width, y: CGFloat(H) / size.height)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            return true
        }
        guard drawn else { return nil }
        if k == 1 { return image(big, width, height) }
        var small = [UInt8](repeating: 255, count: width * height * 4)
        let area = k * k, half = area / 2
        big.withUnsafeBufferPointer { B in
            small.withUnsafeMutableBufferPointer { S in
                for y in 0..<height {
                    for x in 0..<width {
                        var r = 0, g = 0, b = 0
                        for dy in 0..<k {
                            var i = ((y * k + dy) * W + x * k) * 4
                            for _ in 0..<k { r += Int(B[i]); g += Int(B[i + 1]); b += Int(B[i + 2]); i += 4 }
                        }
                        let o = (y * width + x) * 4
                        S[o] = UInt8((r + half) / area); S[o + 1] = UInt8((g + half) / area); S[o + 2] = UInt8((b + half) / area)
                    }
                }
            }
        }
        return image(small, width, height)
    }

    private static func image(_ bytes: [UInt8], _ width: Int, _ height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The page's visible size in points, as a reader shows it (crop box, turned by the page's rotation).
    private static func shownSize(of page: CGPDFPage) -> CGSize {
        var box = page.getBoxRect(.cropBox)
        if box.isEmpty { box = page.getBoxRect(.mediaBox) }
        return page.rotationAngle % 180 != 0 ? CGSize(width: box.height, height: box.width) : box.size
    }
}
