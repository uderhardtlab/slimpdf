import CoreGraphics
import Foundation

/// How alike two pictures are. 1.0 means identical.
public struct Similarity: Sendable, Equatable {
    /// Average over all regions.
    public let mean: Double
    /// The 1st percentile of the regions that contain detail. This is what catches damage to a few
    /// bright structures on a dark background, which an average hides.
    public let worst: Double
    public init(mean: Double, worst: Double) { self.mean = mean; self.worst = worst }
}

public enum QualityGuard {
    /// Structural similarity (SSIM, with its brightness term replaced, see below) over 8x8 windows,
    /// stepped by 4 pixels so JPEG block edges fall inside windows.
    /// Colour pictures are scored per red, green and blue channel and the lowest channel counts,
    /// so damage to colour detail is seen even when brightness is unchanged.
    /// `b` is compared at the size of `a`.
    public static func compare(_ a: CGImage, _ b: CGImage) -> Similarity { compare(a, b, counts: nil) }

    /// `counts` says whether the window at x, y with the given width and height takes part. Without it all do.
    static func compare(_ a: CGImage, _ b: CGImage, counts: ((Int, Int, Int, Int) -> Bool)?) -> Similarity {
        let w = a.width, h = a.height
        guard w > 0, h > 0 else { return Similarity(mean: 1, worst: 1) }
        let grey = a.colorSpace?.model == .monochrome && b.colorSpace?.model == .monochrome
        let channels = grey ? 1 : 3
        guard let pa = pixels(a, w, h, grey: grey), let pb = pixels(b, w, h, grey: grey) else { return Similarity(mean: 0, worst: 0) }
        let stride = grey ? 1 : 4
        let win = 8, step = 4
        let ww = min(win, w), wh = min(win, h)
        let n = Double(ww * wh)
        let c2 = 58.5225          // (0.03 * 255)^2, the usual SSIM constant
        var mean = 1.0, worst = 1.0
        pa.withUnsafeBufferPointer { A in
            pb.withUnsafeBufferPointer { B in
                for c in 0..<channels {
                    var all: [Float] = [], signal: [Float] = []
                    all.reserveCapacity(((w - ww) / step + 1) * ((h - wh) / step + 1))
                    var sum = 0.0
                    var y0 = 0
                    while true {
                        var x0 = 0
                        while true {
                            if counts?(x0, y0, ww, wh) ?? true {
                                var sx = 0, sy = 0, sxx = 0, syy = 0, sxy = 0
                                for y in y0..<(y0 + wh) {
                                    var i = (y * w + x0) * stride + c
                                    for _ in 0..<ww {
                                        let p = Int(A[i]), q = Int(B[i])
                                        sx += p; sy += q; sxx += p * p; syy += q * q; sxy += p * q
                                        i += stride
                                    }
                                }
                                let mx = Double(sx) / n, my = Double(sy) / n
                                let vx = Double(sxx) / n - mx * mx, vy = Double(syy) / n - my * my
                                let cov = Double(sxy) / n - mx * my
                                // Structure and contrast as in SSIM. The brightness term of plain SSIM is replaced:
                                // it scores a shift from 0 to 2 on a black background as 0.62 although nobody can see it,
                                // and barely reacts in mid-tones. This one ignores up to 2 levels (JPEG rounding)
                                // and then falls with the shift at any brightness: 4 levels 0.99, 8 levels 0.90.
                                let shift = max(0, abs(mx - my) - 2) / 18
                                let s = (2 * cov + c2) / (vx + vy + c2) / (1 + shift * shift)
                                sum += s
                                all.append(Float(s))
                                if max(vx, vy) > 4 { signal.append(Float(s)) }
                            }
                            if x0 + ww >= w { break }
                            x0 = min(x0 + step, w - ww)
                        }
                        if y0 + wh >= h { break }
                        y0 = min(y0 + step, h - wh)
                    }
                    mean = min(mean, all.isEmpty ? 1 : sum / Double(all.count))
                    worst = min(worst, percentile1(signal.isEmpty ? all : signal))
                }
            }
        }
        return Similarity(mean: min(1, mean), worst: min(1, worst))
    }

    public static func passes(_ s: Similarity, _ level: Level) -> Bool {
        s.mean >= level.settings.guardMeanSSIM && s.worst >= level.settings.guardWorstSSIM
    }

    /// (picture, quality 0...1, full colour detail) -> JPEG bytes
    typealias Encoder = (CGImage, Double, Bool) -> Data?

    /// Encodes JPEG starting at the level's quality, raising by 0.05 until 0.95, the same top for every level:
    /// a stronger level starts lower, and must still find the fine JPEG a gentler level would find.
    /// Each step first tries the usual halved colour detail, then full colour detail.
    /// Returns nil when no try passes the guard. `guardLevel` sets the thresholds when they should
    /// be stricter than the level's own (pictures shown magnified).
    /// `judge` replaces the plain comparison of picture and JPEG, for pictures of which only a part shows.
    public static func guardedJPEG(_ image: CGImage, level: Level, guardLevel: Level? = nil, orientation: Int? = nil,
                                   judge: ((CGImage, CGImage) -> Similarity)? = nil) -> Data? {
        guardedJPEG(image, level: level, guardLevel: guardLevel, judge: judge) { img, q, full in
            ImageCodec.jpeg(img, quality: q, fullChroma: full, orientation: orientation)
        }
    }

    /// No JPEG is saved finer than this.
    static let topQuality = 0.95

    static func guardedJPEG(_ image: CGImage, level: Level, guardLevel: Level? = nil, judge: ((CGImage, CGImage) -> Similarity)? = nil, encode: Encoder) -> Data? {
        let grey = image.colorSpace?.model == .monochrome
        var qualities: [Double] = []
        for k in 0... {
            let q = min(topQuality, level.settings.jpegStartQuality + 0.05 * Double(k))
            if let last = qualities.last, q - last < 0.001 { break }
            qualities.append(q)
        }
        for q in qualities {
            for full in (grey ? [false] : [false, true]) {
                guard let data = encode(image, q, full), let back = ImageCodec.decode(data) else { continue }
                if passes(judge?(image, back) ?? compare(image, back), guardLevel ?? level) { return data }
            }
        }
        return nil
    }

    private static func percentile1(_ values: [Float]) -> Double {
        guard !values.isEmpty else { return 1 }
        let sorted = values.sorted()
        return Double(sorted[Int(Double(sorted.count - 1) * 0.01)])
    }

    /// 8-bit sRGB (4 bytes per pixel) or 8-bit grey (1 byte per pixel), drawn at w x h.
    private static func pixels(_ image: CGImage, _ w: Int, _ h: Int, grey: Bool) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: w * h * (grey ? 1 : 4))
        let ok: Bool = buf.withUnsafeMutableBytes { raw in
            let space = grey ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)! : CGColorSpace(name: CGColorSpace.sRGB)!
            let info = grey ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * (grey ? 1 : 4), space: space, bitmapInfo: info) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }
}
