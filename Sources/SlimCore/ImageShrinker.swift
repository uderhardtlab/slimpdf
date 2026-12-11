import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum TargetFormat: Sendable { case sameAsSource, jpegIfPhotoLike }

public struct ImageOutcome: Sendable {
    public let data: Data
    /// Differs from the source type only with `.jpegIfPhotoLike`.
    public let type: MediaType
}

public enum ImageShrinker {
    /// The smallest whole-pixel size that still covers `needed` on both axes, keeps the aspect ratio
    /// and never upscales. A reduction of less than 10 percent keeps the source size: resampling would
    /// soften the picture for almost no gain.
    public static func fittedSize(source: CGSize, needed: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0, needed.width > 0, needed.height > 0 else { return source }
        let scale = max(needed.width / source.width, needed.height / source.height)
        if scale > 0.9 { return source }
        return CGSize(width: min(source.width, (source.width * scale).rounded(.up)),
                      height: min(source.height, (source.height * scale).rounded(.up)))
    }

    /// Pixel size of a picture file, read from its header only.
    public static func pixelSize(of url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// False when an alpha channel exists but every pixel is opaque.
    public static func hasRealAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return true }      // cannot tell, so assume it matters
        return buf.contains { $0 != 255 }
    }

    /// Makes one picture file smaller. nil means "leave this item alone": unreadable, CMYK, animated,
    /// an unsupported type, already efficient, quality cannot be kept, or the result is not at least 10 percent smaller.
    ///
    /// - Parameters:
    ///   - needed: the pixel size the picture needs where it is shown largest.
    ///   - strictGuard: use the gentle quality thresholds whatever the level (for pictures shown magnified).
    public static func shrink(_ url: URL, needed: CGSize, format: TargetFormat, level: Level, strictGuard: Bool = false) -> ImageOutcome? {
        let type = MediaSniffer.type(of: url)
        guard type == .jpeg || type == .png || type == .tiff else { return nil }
        guard let sourceBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int), sourceBytes > 0,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) == 1,
              CGImageSourceGetStatus(src) == .statusComplete,
              CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete,
              endsProperly(url, type),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              image.width > 0, image.height > 0,
              let space = image.colorSpace else { return nil }
        let model = space.model == .indexed ? (space.baseColorSpace?.model ?? .unknown) : space.model
        guard model == .rgb || model == .monochrome else { return nil }

        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        let orientation = props[kCGImagePropertyOrientation] as? Int
        var need = needed
        if let o = orientation, (5...8).contains(o) {
            // The tag swaps the axes for programs that honour it. Size for both readings.
            let m = max(needed.width, needed.height)
            need = CGSize(width: m, height: m)
        }
        let sourceSize = CGSize(width: image.width, height: image.height)
        let target = fittedSize(source: sourceSize, needed: need)
        let downscaled = target != sourceSize
        let realAlpha = hasRealAlpha(image)
        let guardLevel: Level = strictGuard ? .gentle : level

        if type == .jpeg && !downscaled {
            // Re-encoding a JPEG at the same size only pays for very heavy files.
            let bitsPerPixel = Double(sourceBytes) * 8 / Double(image.width * image.height)
            if bitsPerPixel < 2.5 { return nil }
        }
        guard let reference = render(image, size: target, keepAlpha: realAlpha) else { return nil }

        let data: Data?
        let outType: MediaType
        switch (type, format) {
        case (.jpeg, _):
            data = QualityGuard.guardedJPEG(reference, level: level, guardLevel: guardLevel, orientation: orientation)
            outType = .jpeg
        case (.png, .sameAsSource):
            data = ImageCodec.png(reference); outType = .png
        case (.tiff, .sameAsSource):
            data = ImageCodec.tiffLZW(reference, orientation: orientation); outType = .tiff
        default:
            let png = ImageCodec.png(reference)
            var jpeg: Data?
            if !realAlpha { jpeg = QualityGuard.guardedJPEG(reference, level: level, guardLevel: guardLevel, orientation: orientation) }
            if let j = jpeg, let p = png, Double(j.count) <= 0.7 * Double(p.count) { data = j; outType = .jpeg }
            else if let j = jpeg, png == nil { data = j; outType = .jpeg }
            else { data = png; outType = .png }
        }
        guard let out = data, Double(out.count) <= 0.9 * Double(sourceBytes) else { return nil }
        return ImageOutcome(data: out, type: outType)
    }

    /// ImageIO decodes cut-off files without complaint, so check the end marker ourselves.
    /// PNG must end with its IEND chunk; JPEG must hold its end marker in the last bytes.
    static func endsProperly(_ url: URL, _ type: MediaType) -> Bool {
        guard type == .png || type == .jpeg else { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end >= 12 else { return false }
        let take = min(end, 4096)
        try? handle.seek(toOffset: end - take)
        let tail = [UInt8]((try? handle.read(upToCount: Int(take))) ?? Data())
        if type == .png {
            return tail.count >= 12 && Array(tail.suffix(12)) == [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
        }
        // Cameras sometimes append data after the end marker, so look in the last 4 KB.
        var i = tail.count - 2
        while i >= 0 { if tail[i] == 0xFF && tail[i + 1] == 0xD9 { return true }; i -= 1 }
        return false
    }

    /// Draws the picture at `size` with 8 bits per channel in its own colour space (sRGB or generic grey if that cannot be drawn into).
    static func render(_ image: CGImage, size: CGSize, keepAlpha: Bool) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0, let source = image.colorSpace else { return nil }
        let base = source.model == .indexed ? (source.baseColorSpace ?? source) : source
        let grey = base.model == .monochrome && !keepAlpha
        let space: CGColorSpace
        if grey {
            space = base.supportsOutput ? base : CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!
        } else {
            space = (base.model == .rgb && base.supportsOutput) ? base : CGColorSpace(name: CGColorSpace.sRGB)!
        }
        let info = grey ? CGImageAlphaInfo.none.rawValue
                        : (keepAlpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

/// Reading and writing picture files through ImageIO.
enum ImageCodec {
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// `fullChroma` stores colour detail at full resolution (4:4:4). ImageIO halves it by default below quality 1.
    /// The two keys are not documented by Apple; `testFullColourKeyStillWorks` pins that they still work.
    static func jpeg(_ image: CGImage, quality: Double, fullChroma: Bool, orientation: Int? = nil) -> Data? {
        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true],
        ]
        if fullChroma {
            props["kCGImageDestinationChromaSubSamplingX" as CFString] = 1
            props["kCGImageDestinationChromaSubSamplingY" as CFString] = 1
        }
        if let o = orientation { props[kCGImagePropertyOrientation] = o }
        return write(image, .jpeg, props)
    }

    static func png(_ image: CGImage) -> Data? { write(image, .png, [:]) }

    static func tiffLZW(_ image: CGImage, orientation: Int? = nil) -> Data? {
        var props: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]]
        if let o = orientation { props[kCGImagePropertyOrientation] = o }
        return write(image, .tiff, props)
    }

    private static func write(_ image: CGImage, _ type: UTType, _ props: [CFString: Any]) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length > 0 else { return nil }
        return data as Data
    }
}
