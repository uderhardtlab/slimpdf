import Foundation
@testable import SlimCore

/// A throwaway folder for one test.
final class TempDir {
    let url: URL
    init(_ name: String = "slim-test") {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String, _ bytes: [UInt8]) -> URL {
        let u = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(bytes).write(to: u)
        return u
    }
    func file(_ name: String, _ data: Data) -> URL { file(name, [UInt8](data)) }
    func sub(_ name: String) -> URL {
        let u = url.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

/// A file with a size but nothing on disk, which is how a file that lives only in the cloud looks.
func sparse(_ url: URL, _ bytes: UInt64) {
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try! FileHandle(forWritingTo: url)
    try! handle.truncate(atOffset: bytes)
    try! handle.close()
}

func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
func size(_ url: URL) -> Int64 { Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) }

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum Pattern { case photo, flat, sparseBright }

enum Pictures {
    /// Builds an 8-bit RGBA picture from a function of (x, y) giving straight (not premultiplied) r, g, b, a.
    static func make(_ w: Int, _ h: Int, alpha: Bool = false, _ f: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b, a) = f(x, y)
                let i = (y * w + x) * 4
                if alpha {
                    px[i] = UInt8(Int(r) * Int(a) / 255); px[i + 1] = UInt8(Int(g) * Int(a) / 255)
                    px[i + 2] = UInt8(Int(b) * Int(a) / 255); px[i + 3] = a
                } else {
                    px[i] = r; px[i + 1] = g; px[i + 2] = b; px[i + 3] = 255
                }
            }
        }
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
        return ctx.makeImage()!
    }

    /// Small dark marks on a light ground, like the lettering in a slide that was saved as a picture.
    /// With `stain` a band of another colour lies over part of it. With `grain` every pixel carries a little noise,
    /// as a real rendered slide does, so that the picture does not pack down to nothing.
    static func lettering(_ w: Int, _ h: Int, stain: Bool = false, grain: Bool = false, stroke k: Int = 2) -> CGImage {
        make(w, h) { x, y in
            var n = 0
            if grain {
                var hash = UInt32(truncatingIfNeeded: x &* 73856093 ^ y &* 19349663)
                hash ^= hash >> 13; hash = hash &* 1274126177; hash ^= hash >> 16
                n = Int(hash % 9) - 4
            }
            func v(_ c: Int) -> UInt8 { UInt8(max(0, min(255, c + n))) }
            let cell = (x / k) &* 7 &+ (y / k) &* 13
            if cell % 5 == 0 || (y / k) % 7 == 0 && (x / k) % 3 != 0 { return (v(25), v(25), v(40), 255) }
            if stain && x > w * 2 / 5 && x < w * 3 / 5 { return (v(150), v(40), v(40), 255) }
            return (v(246), v(246), v(242), 255)
        }
    }

    /// The same picture with other pixel counts, smoothly resampled.
    static func resized(_ image: CGImage, _ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    static func image(_ p: Pattern, _ w: Int, _ h: Int) -> CGImage {
        switch p {
        case .photo:
            return make(w, h) { x, y in
                func ch(_ c: Double) -> UInt8 {
                    let fx = Double(x), fy = Double(y)
                    let v = 128 + 50 * sin(fx * 0.031 + c) + 40 * sin(fy * 0.047 + 1.3 * c)
                        + 25 * sin((fx + fy) * 0.013) + 10 * sin(fx * 0.31 + fy * 0.27 + c)
                    return UInt8(max(0, min(255, v)))
                }
                return (ch(0), ch(2), ch(4), 255)
            }
        case .flat:
            return make(w, h) { x, y in
                if x < w / 2 && y < h / 2 { return (30, 60, 200, 255) }
                if x >= w / 2 && y < h / 2 { return (255, 255, 255, 255) }
                if (x + y) % 97 < 3 { return (0, 0, 0, 255) }
                return (220, 40, 40, 255)
            }
        case .sparseBright:
            // Black field with a few small bright spots, like a fluorescence picture.
            var spots: [(Double, Double)] = []
            var seed: UInt64 = 42
            func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33) / Double(1 << 31) }
            for _ in 0..<14 { spots.append((20 + next() * Double(w - 40), 20 + next() * Double(h - 40))) }
            return make(w, h) { x, y in
                var v = 0.0
                for (sx, sy) in spots {
                    let d2 = (Double(x) - sx) * (Double(x) - sx) + (Double(y) - sy) * (Double(y) - sy)
                    if d2 < 100 { v += 255 * exp(-d2 / 4.5) }
                }
                let g = UInt8(max(0, min(255, v)))
                return (g / 4, g, g / 3, 255)
            }
        }
    }

    /// The picture as sRGB bytes, four per pixel (red, green, blue, unused), top row first.
    static func bytes(of image: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        px.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return px
    }

    /// A grey picture, one byte per pixel, from a function of (x, y). The way a PDF stores a mask.
    static func plane(_ w: Int, _ h: Int, _ f: (Int, Int) -> UInt8) -> CGImage {
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { px[y * w + x] = f(x, y) } }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func grey(_ w: Int, _ h: Int) -> CGImage {
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            px[y * w + x] = UInt8(max(0, min(255, 128 + 60 * sin(Double(x) * 0.05) + 50 * sin(Double(y) * 0.031) + 12 * sin(Double(x + y) * 0.4))))
        } }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        return ctx.makeImage()!
    }

    static func sixteenBit(_ image: CGImage) -> CGImage {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 8,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()!
    }

    static func cmyk(_ w: Int, _ h: Int) -> CGImage {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) { px[i * 4] = UInt8(i % 251); px[i * 4 + 1] = UInt8((i / 3) % 200); px[i * 4 + 2] = 40; px[i * 4 + 3] = 10 }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.genericCMYK)!, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        return ctx.makeImage()!
    }

    /// Writes one or more frames. `properties` go to every frame.
    @discardableResult
    static func write(_ images: [CGImage], _ type: UTType, to url: URL, properties: [CFString: Any] = [:]) -> URL {
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, images.count, nil)!
        for image in images { CGImageDestinationAddImage(dest, image, properties as CFDictionary) }
        precondition(CGImageDestinationFinalize(dest), "could not write \(url.lastPathComponent)")
        return url
    }

    static func read(_ data: Data) -> (image: CGImage, properties: [CFString: Any], frames: Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        return (image, props, CGImageSourceGetCount(src))
    }

    /// The luma and chroma sampling factors from a JPEG's frame header, e.g. [[2,2],[1,1],[1,1]] for 4:2:0.
    static func jpegSampling(_ data: Data) -> [[Int]]? {
        let d = [UInt8](data); var i = 2
        while i + 4 < d.count, d[i] == 0xFF {
            let marker = d[i + 1], n = Int(d[i + 2]) << 8 | Int(d[i + 3])
            if marker == 0xC0 || marker == 0xC1 || marker == 0xC2 {
                let comps = Int(d[i + 9])
                return (0..<comps).map { [Int(d[i + 11 + 3 * $0] >> 4), Int(d[i + 11 + 3 * $0] & 15)] }
            }
            i += 2 + n
        }
        return nil
    }
}
