import CoreGraphics
import Foundation

/// Compares two PDFs by how their pages look. This is the safety net behind the per-picture check: it uses
/// Apple's renderer, not the engine that wrote the copy, so it sees the file the way Preview will show it.
public enum PDFCompare {
    static let dpi = 150.0
    static let maxEdge = 3000.0
    static let maxPages = 12

    /// Renders up to 12 evenly spread pages of both files and returns the lowest scores found.
    public static func compare(_ a: URL, _ b: URL) throws -> Similarity {
        guard let da = CGPDFDocument(a as CFURL), let db = CGPDFDocument(b as CFURL) else { throw SlimError.damaged }
        guard da.numberOfPages == db.numberOfPages else { throw SlimError.checkFailed("the page count changed") }
        var lowest = Similarity(mean: 1, worst: 1)
        for n in sampledPages(of: da.numberOfPages) {
            guard let pa = da.page(at: n), let pb = db.page(at: n), let ia = render(pa), let ib = render(pb),
                  ia.width == ib.width, ia.height == ib.height else { return Similarity(mean: 0, worst: 0) }
            let s = QualityGuard.compare(ia, ib)
            lowest = Similarity(mean: min(lowest.mean, s.mean), worst: min(lowest.worst, s.worst))
        }
        return lowest
    }

    /// Page numbers (from 1) to look at: all of them up to 12, else 12 spread from the first to the last.
    static func sampledPages(of count: Int) -> [Int] {
        guard count > 0 else { return [] }
        if count <= maxPages { return Array(1...count) }
        var seen: Set<Int> = [], out: [Int] = []
        for i in 0..<maxPages {
            let n = 1 + Int((Double(i) * Double(count - 1) / Double(maxPages - 1)).rounded())
            if seen.insert(n).inserted { out.append(n) }
        }
        return out
    }

    /// One page on white at 150 pixels per inch, at most 3000 pixels on the long side.
    static func render(_ page: CGPDFPage) -> CGImage? {
        var box = page.getBoxRect(.cropBox)
        if box.isEmpty { box = page.getBoxRect(.mediaBox) }
        var size = box.size
        if page.rotationAngle % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(dpi / 72, maxEdge / Double(max(size.width, size.height)))
        let w = max(1, Int((Double(size.width) * scale).rounded(.up))), h = max(1, Int((Double(size.height) * scale).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}
