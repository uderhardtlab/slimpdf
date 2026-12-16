import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SlimCore

@Suite struct QualityGuardTests {
    @Test func testIdenticalImagesScoreOne() {
        let a = Pictures.image(.photo, 200, 160)
        let s = QualityGuard.compare(a, a)
        #expect(s.mean == 1.0)
        #expect(s.worst == 1.0)
        #expect(QualityGuard.passes(s, .gentle))
    }

    // Pins the fluorescence rule of the design (section 9): a few damaged bright spots on black must not hide in the average.
    @Test func testWorstRegionCatchesSparseBrightDamage() throws {
        let a = Pictures.image(.sparseBright, 512, 512)
        let bytes = try #require(ImageCodec.jpeg(a, quality: 0.2, fullChroma: false))
        let damaged = try #require(ImageCodec.decode(bytes))
        let s = QualityGuard.compare(a, damaged)
        #expect(s.mean >= 0.975, "mean \(s.mean)")
        #expect(s.worst < 0.92, "worst \(s.worst)")
        #expect(QualityGuard.passes(s, .balanced) == false)
        // The damage is plain to see. No level may let it through.
        for level in Level.allCases { #expect(QualityGuard.passes(s, level) == false, "\(level)") }
    }

    @Test func testColourDamageIsSeenEvenWhenBrightnessIsEqual() {
        // Two pictures with the same brightness pattern, but red and blue swapped in the detail.
        let a = Pictures.make(128, 128) { x, y in (x / 8 + y / 8) % 2 == 0 ? (200, 60, 60, 255) : (60, 60, 200, 255) }
        let b = Pictures.make(128, 128) { x, y in (x / 8 + y / 8) % 2 == 0 ? (60, 60, 200, 255) : (200, 60, 60, 255) }
        for level in Level.allCases { #expect(QualityGuard.passes(QualityGuard.compare(a, b), level) == false, "\(level)") }
    }

    @Test func testDifferentSizesAreComparedAtTheFirstSize() {
        let a = Pictures.image(.photo, 200, 160)
        let half = ImageShrinker.render(a, size: CGSize(width: 100, height: 80), keepAlpha: false)!
        let s = QualityGuard.compare(a, half)
        #expect(s.mean > 0.8 && s.mean < 1.0, "mean \(s.mean)")
    }

    @Test func testInvisibleShiftOfBlackIsNotPunishedButAVisibleCastIs() {
        let black = Pictures.make(64, 64) { _, _ in (0, 0, 0, 255) }
        let nearBlack = Pictures.make(64, 64) { _, _ in (2, 2, 2, 255) }
        #expect(QualityGuard.compare(black, nearBlack).mean == 1.0)
        let grey = Pictures.make(64, 64) { _, _ in (128, 128, 128, 255) }
        let cast = Pictures.make(64, 64) { _, _ in (128, 128, 140, 255) }
        // Not even the level that accepts visible loss accepts a colour cast.
        for level in Level.allCases { #expect(QualityGuard.passes(QualityGuard.compare(grey, cast), level) == false, "\(level)") }
    }

    @Test func testTinyImagesDoNotCrash() {
        let a = Pictures.image(.photo, 3, 5)
        #expect(QualityGuard.compare(a, a).mean == 1.0)
    }

    @Test func testGuardedJPEGRaisesQualityThenGivesUp() {
        let a = Pictures.image(.photo, 160, 160)
        var tried: [String] = []
        let alwaysBad: QualityGuard.Encoder = { image, quality, full in
            tried.append(String(format: "%.2f%@", quality, full ? "f" : ""))
            return ImageCodec.jpeg(Pictures.image(.flat, 160, 160), quality: 0.5, fullChroma: false)
        }
        #expect(QualityGuard.guardedJPEG(a, level: .balanced, encode: alwaysBad) == nil)
        #expect(tried == ["0.82", "0.82f", "0.87", "0.87f", "0.92", "0.92f", "0.95", "0.95f"])

        tried = []
        let goodFromNinety: QualityGuard.Encoder = { image, quality, full in
            tried.append(String(format: "%.2f%@", quality, full ? "f" : ""))
            return quality >= 0.9 ? ImageCodec.jpeg(image, quality: 0.98, fullChroma: true)
                                  : ImageCodec.jpeg(Pictures.image(.flat, 160, 160), quality: 0.5, fullChroma: false)
        }
        #expect(QualityGuard.guardedJPEG(a, level: .balanced, encode: goodFromNinety) != nil)
        #expect(tried.last == "0.92")
    }

    @Test func testGentleStartsAtNinetyAndStopsAtNinetyFive() {
        var tried: [Double] = []
        let bad: QualityGuard.Encoder = { _, q, _ in tried.append(q); return nil }
        #expect(QualityGuard.guardedJPEG(Pictures.image(.photo, 64, 64), level: .gentle, encode: bad) == nil)
        #expect(tried.map { ($0 * 100).rounded() } == [90, 90, 95, 95])
    }

    // A stronger level starts lower. It must still be able to climb as high as a gentler one, or a picture that
    // needs a fine JPEG would stay large at Strong and get small at Balanced.
    // Some pictures are judged the same way at every level (those shown magnified). For them only the steps differ.
    // If a stronger level could not stop where a gentler one stops, it would store the finer, larger JPEG.
    @Test func testFromBalancedOnAStrongerLevelCanStopWhereverAGentlerOneStops() {
        func steps(_ level: Level) -> Set<Int> {
            var tried: Set<Int> = []
            let bad: QualityGuard.Encoder = { _, q, _ in tried.insert(Int((q * 100).rounded())); return nil }
            _ = QualityGuard.guardedJPEG(Pictures.image(.photo, 64, 64), level: level, encode: bad)
            return tried
        }
        #expect(steps(.strong).isSuperset(of: steps(.balanced)))
        #expect(steps(.smallest).isSuperset(of: steps(.strong)))
    }

    @Test func testEveryLevelClimbsToTheSameTopQuality() {
        for (level, steps) in [(Level.gentle, [90, 95]), (.balanced, [82, 87, 92, 95]), (.strong, [72, 77, 82, 87, 92, 95]),
                               (.smallest, [62, 67, 72, 77, 82, 87, 92, 95])] as [(Level, [Double])] {
            var tried: [Double] = []
            let bad: QualityGuard.Encoder = { _, q, full in if !full { tried.append((q * 100).rounded()) }; return nil }
            #expect(QualityGuard.guardedJPEG(Pictures.image(.photo, 64, 64), level: level, encode: bad) == nil)
            #expect(tried == steps, "\(level)")
        }
        let a = Pictures.image(.photo, 160, 160)
        let goodFromNinety: QualityGuard.Encoder = { image, quality, _ in
            quality >= 0.9 ? ImageCodec.jpeg(image, quality: 0.98, fullChroma: true) : ImageCodec.jpeg(Pictures.image(.flat, 160, 160), quality: 0.5, fullChroma: false)
        }
        for level in Level.allCases { #expect(QualityGuard.guardedJPEG(a, level: level, encode: goodFromNinety) != nil, "\(level)") }
    }

    @Test func testFullColourKeyStillWorks() throws {
        let a = Pictures.image(.photo, 64, 64)
        let halved = try #require(ImageCodec.jpeg(a, quality: 0.8, fullChroma: false))
        let full = try #require(ImageCodec.jpeg(a, quality: 0.8, fullChroma: true))
        #expect(Pictures.jpegSampling(halved) == [[2, 2], [1, 1], [1, 1]])
        #expect(Pictures.jpegSampling(full) == [[1, 1], [1, 1], [1, 1]])
    }
}

@Suite struct ImageShrinkerTests {
    @Test func testFittedSizeIsNotPushedUpByRoundingNoise() {
        // 2880 / 3200 is not exact in binary: the result must still be 2880, not 2881.
        #expect(ImageShrinker.fittedSize(source: CGSize(width: 3200, height: 2400), needed: CGSize(width: 2880, height: 1)) == CGSize(width: 2880, height: 2160))
        #expect(ImageShrinker.fittedSize(source: CGSize(width: 1000, height: 3000), needed: CGSize(width: 1, height: 2100)) == CGSize(width: 700, height: 2100))
        #expect(ImageShrinker.fittedSize(source: CGSize(width: 1001, height: 1001), needed: CGSize(width: 500.2, height: 500.2)) == CGSize(width: 501, height: 501))
    }

    let t = TempDir()
    private func sniff(_ d: Data) -> MediaType { MediaSniffer.type(ofHeader: [UInt8](d.prefix(32))) }

    @Test func testFittedSizeNeverUpscales() {
        #expect(ImageShrinker.fittedSize(source: CGSize(width: 800, height: 600), needed: CGSize(width: 2000, height: 2000)) == CGSize(width: 800, height: 600))
    }

    @Test func testFittedSizeCoversNeededKeepsAspect() {
        let s = ImageShrinker.fittedSize(source: CGSize(width: 4000, height: 3000), needed: CGSize(width: 1000, height: 1000))
        #expect(abs(s.width - 1334) <= 1)
        #expect(s.height == 1000)
    }

    @Test func testFittedSizeKeepsPixelsWhenTheGainIsSmall() {
        #expect(ImageShrinker.fittedSize(source: CGSize(width: 1000, height: 1000), needed: CGSize(width: 930, height: 930)) == CGSize(width: 1000, height: 1000))
    }

    @Test func testOversizedJPEGIsDownscaledToFittedSize() throws {
        let url = Pictures.write([Pictures.image(.photo, 1600, 1200)], .jpeg, to: t.url.appendingPathComponent("big.jpg"),
                                 properties: [kCGImageDestinationLossyCompressionQuality: 0.95])
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 400, height: 400), format: .sameAsSource, level: .balanced))
        #expect(out.type == .jpeg)
        let img = try #require(Pictures.read(out.data)).image
        #expect(abs(img.width - 534) <= 1 && img.height == 400)
        #expect(Int64(out.data.count) < size(url) / 2)
    }

    @Test func testOpaquePhotoPNGBecomesJPEGForPowerPoint() throws {
        let url = Pictures.write([Pictures.image(.photo, 600, 600)], .png, to: t.url.appendingPathComponent("photo.png"))
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 600, height: 600), format: .jpegIfPhotoLike, level: .balanced))
        #expect(out.type == .jpeg)
        #expect(sniff(out.data) == .jpeg)
        #expect(Double(out.data.count) < 0.7 * Double(size(url)))
        let back = try #require(Pictures.read(out.data)).image
        #expect(QualityGuard.passes(QualityGuard.compare(Pictures.image(.photo, 600, 600), back), .balanced))
    }

    @Test func testSameAsSourceKeepsPNGEvenForPhotos() throws {
        let url = Pictures.write([Pictures.image(.photo, 1200, 1200)], .png, to: t.url.appendingPathComponent("photo.png"))
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 300, height: 300), format: .sameAsSource, level: .balanced))
        #expect(out.type == .png && sniff(out.data) == .png)
        let back = try #require(Pictures.read(out.data))
        #expect(back.image.width == 300)
    }

    @Test func testFlatPNGStaysPNG() throws {
        let url = Pictures.write([Pictures.image(.flat, 1600, 1600)], .png, to: t.url.appendingPathComponent("chart.png"))
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 400, height: 400), format: .jpegIfPhotoLike, level: .balanced))
        #expect(out.type == .png && sniff(out.data) == .png)
    }

    @Test func testPNGWithRealAlphaStaysPNG() throws {
        let base = Pictures.make(1200, 1200, alpha: true) { x, y in (UInt8(x % 256), UInt8(y % 256), 90, UInt8(min(255, x / 4))) }
        let url = Pictures.write([base], .png, to: t.url.appendingPathComponent("cutout.png"))
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 300, height: 300), format: .jpegIfPhotoLike, level: .balanced))
        #expect(out.type == .png)
        let back = try #require(Pictures.read(out.data)).image
        #expect(ImageShrinker.hasRealAlpha(back))
    }

    @Test func testOpaqueAlphaChannelCountsAsNoAlpha() throws {
        let opaque = Pictures.make(600, 600, alpha: true) { x, y in
            return (UInt8((x * 7 + y * 3) % 256), UInt8(128 + 60 * sin(Double(x) * 0.05)), UInt8(128 + 60 * sin(Double(y) * 0.04)), 255)
        }
        #expect(opaque.alphaInfo == .premultipliedLast)
        #expect(ImageShrinker.hasRealAlpha(opaque) == false)
        let seeThrough = Pictures.make(40, 40, alpha: true) { x, _ in (10, 20, 30, x == 7 ? 254 : 255) }
        #expect(ImageShrinker.hasRealAlpha(seeThrough))
        #expect(ImageShrinker.hasRealAlpha(Pictures.image(.photo, 20, 20)) == false)
    }

    @Test func testOpaquePNGWithAlphaChannelCanStillBecomeJPEG() throws {
        let opaque = Pictures.make(600, 600, alpha: true) { x, y in
            (UInt8(128 + 100 * sin(Double(x) * 0.03)), UInt8(128 + 60 * sin(Double(x + y) * 0.05)), UInt8(128 + 60 * sin(Double(y) * 0.04)), 255)
        }
        let url = Pictures.write([opaque], .png, to: t.url.appendingPathComponent("opaque.png"))
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 600, height: 600), format: .jpegIfPhotoLike, level: .balanced))
        #expect(out.type == .jpeg)
    }

    @Test func testTIFFStaysTIFFAndIsLZW() throws {
        let url = Pictures.write([Pictures.image(.photo, 1000, 1000)], .tiff, to: t.url.appendingPathComponent("scan.tif"),
                                 properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]])
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 500, height: 500), format: .sameAsSource, level: .balanced))
        #expect(out.type == .tiff && sniff(out.data) == .tiff)
        let back = try #require(Pictures.read(out.data))
        let tiff = back.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFCompression] as? Int == 5)
        #expect(back.image.width == 500)
    }

    @Test func testTIFFBecomesJPEGOrPNGForPowerPoint() throws {
        let url = Pictures.write([Pictures.image(.photo, 800, 800)], .tiff, to: t.url.appendingPathComponent("scan.tif"),
                                 properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]])
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 800, height: 800), format: .jpegIfPhotoLike, level: .balanced))
        #expect(out.type == .jpeg)
    }

    @Test func testGreyStaysGrey() throws {
        let png = Pictures.write([Pictures.grey(1200, 900)], .png, to: t.url.appendingPathComponent("grey.png"))
        for format in [TargetFormat.sameAsSource, .jpegIfPhotoLike] {
            let out = try #require(ImageShrinker.shrink(png, needed: CGSize(width: 300, height: 300), format: format, level: .balanced))
            let back = try #require(Pictures.read(out.data)).image
            #expect(back.colorSpace?.model == .monochrome, "format \(format)")
            #expect(back.bitsPerPixel == 8)
        }
    }

    @Test func testSixteenBitBecomesEightBit() throws {
        let url = Pictures.write([Pictures.sixteenBit(Pictures.image(.photo, 400, 400))], .png, to: t.url.appendingPathComponent("deep.png"))
        let deep = try #require(Pictures.read(try Data(contentsOf: url)))
        #expect(deep.image.bitsPerComponent == 16)
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 400, height: 400), format: .sameAsSource, level: .balanced))
        #expect(out.type == .png)
        let back = try #require(Pictures.read(out.data))
        #expect(back.image.bitsPerComponent == 8)
    }

    @Test func testNotTenPercentSmallerReturnsNil() {
        let url = Pictures.write([Pictures.image(.photo, 500, 500)], .jpeg, to: t.url.appendingPathComponent("lean.jpg"),
                                 properties: [kCGImageDestinationLossyCompressionQuality: 0.6])
        #expect(ImageShrinker.shrink(url, needed: CGSize(width: 500, height: 500), format: .sameAsSource, level: .balanced) == nil)
        let png = Pictures.write([Pictures.image(.flat, 300, 300)], .png, to: t.url.appendingPathComponent("lean.png"))
        #expect(ImageShrinker.shrink(png, needed: CGSize(width: 300, height: 300), format: .sameAsSource, level: .balanced) == nil)
    }

    @Test func testOrientationTagSurvives() throws {
        let url = Pictures.write([Pictures.image(.photo, 1600, 1200)], .jpeg, to: t.url.appendingPathComponent("turned.jpg"),
                                 properties: [kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyOrientation: 6])
        let out = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 300, height: 400), format: .sameAsSource, level: .balanced))
        let back = try #require(Pictures.read(out.data))
        #expect(back.properties[kCGImagePropertyOrientation] as? Int == 6)
        // A turned picture is sized for its longer needed side on both axes, so neither reading of the tag is short of pixels.
        #expect(back.image.height >= 400 && back.image.width >= 400)
    }

    @Test func testStrictGuardNeverGivesABiggerLossThanTheNormalOne() throws {
        let url = Pictures.write([Pictures.image(.photo, 600, 600)], .png, to: t.url.appendingPathComponent("photo.png"))
        let normal = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 600, height: 600), format: .jpegIfPhotoLike, level: .strong))
        let strict = try #require(ImageShrinker.shrink(url, needed: CGSize(width: 600, height: 600), format: .jpegIfPhotoLike, level: .strong, strictGuard: true))
        let original = Pictures.image(.photo, 600, 600)
        let normalBack = try #require(Pictures.read(normal.data)), strictBack = try #require(Pictures.read(strict.data))
        let sNormal = QualityGuard.compare(original, normalBack.image)
        let sStrict = QualityGuard.compare(original, strictBack.image)
        #expect(QualityGuard.passes(sStrict, .gentle))
        #expect(sStrict.mean >= sNormal.mean)
    }

    // Review Focus 4
    @Test func testCMYKJPEGLeftAlone() throws {
        let url = Pictures.write([Pictures.cmyk(800, 800)], .jpeg, to: t.url.appendingPathComponent("print.jpg"),
                                 properties: [kCGImageDestinationLossyCompressionQuality: 1.0])
        let made = try #require(Pictures.read(try Data(contentsOf: url)))
        #expect(made.image.colorSpace?.model == .cmyk)
        #expect(ImageShrinker.shrink(url, needed: CGSize(width: 100, height: 100), format: .sameAsSource, level: .strong) == nil)
    }

    @Test func testAnimatedGIFAndAPNGLeftAlone() throws {
        let frames = [Pictures.image(.photo, 400, 400), Pictures.image(.flat, 400, 400)]
        let gif = Pictures.write(frames, .gif, to: t.url.appendingPathComponent("anim.gif"))
        let apng = Pictures.write(frames, .png, to: t.url.appendingPathComponent("anim.png"))
        let made = try #require(Pictures.read(try Data(contentsOf: apng)))
        #expect(made.frames == 2)
        #expect(ImageShrinker.shrink(gif, needed: CGSize(width: 50, height: 50), format: .jpegIfPhotoLike, level: .strong) == nil)
        #expect(ImageShrinker.shrink(apng, needed: CGSize(width: 50, height: 50), format: .jpegIfPhotoLike, level: .strong) == nil)
        let still = Pictures.write([frames[0]], .gif, to: t.url.appendingPathComponent("still.gif"))
        #expect(ImageShrinker.shrink(still, needed: CGSize(width: 50, height: 50), format: .jpegIfPhotoLike, level: .strong) == nil)
    }

    @Test func testZeroByteAndGarbageLeftAlone() {
        let empty = t.file("empty.png", [])
        let garbage = t.file("garbage.jpg", [0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 7, count: 500))
        let missing = t.url.appendingPathComponent("nope.png")
        for u in [empty, garbage, missing] {
            #expect(ImageShrinker.shrink(u, needed: CGSize(width: 10, height: 10), format: .sameAsSource, level: .balanced) == nil)
        }
        let whole = Pictures.write([Pictures.image(.photo, 300, 300)], .png, to: t.url.appendingPathComponent("whole.png"))
        let cut = t.file("cut.png", try! Data(contentsOf: whole).prefix(2000))
        #expect(ImageShrinker.shrink(cut, needed: CGSize(width: 100, height: 100), format: .sameAsSource, level: .balanced) == nil)
    }
}
