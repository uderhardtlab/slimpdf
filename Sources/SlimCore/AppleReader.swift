import AVFoundation
import CoreGraphics
import Foundation

/// How far apart two movies are drawn, in steps of 0...255.
struct DrawnDifference: Equatable {
    /// The largest difference of one raster cell's mean colour, in any frame and colour channel.
    var worstCell: Double
    /// The largest shift shared by all cells of about the same brightness, in any colour channel.
    var toneShift: Double

    /// Compression moves single cells this way and that. A wrong colour label or brightness curve moves all
    /// cells of a brightness the same way. The limits come from real movies (docs/findings.md).
    var isSame: Bool { worstCell <= AppleReader.cellTolerance && toneShift <= AppleReader.toneTolerance }
}

/// One frame as drawn: when that frame starts on the movie's clock, and its mean colours.
struct DrawnFrame: Equatable {
    var time: Double
    var cells: [Double]
}

/// Apple's own movie reader. Keynote and PowerPoint on a Mac show movies through it, so what it reports
/// and draws is what the person sees. Only callback calls are used here, never `await` and never AVAssetReader:
/// both need a free thread of Swift's task pool, and a caller that blocks its thread may have used them all up.
enum AppleReader {
    static let cellTolerance = 8.0
    static let toneTolerance = 3.0
    /// Cells are grouped by their brightness in the original, in steps of this size. A group counts from
    /// `toneCells` cells on.
    static let toneStep = 32.0, toneCells = 8
    /// Frames are drawn at `raster` x `raster` pixels and averaged over a `grid` x `grid` raster of cells.
    static let raster = 192, grid = 8
    /// A reader that never answers must not hang the app: after this many seconds the answer is "cannot tell".
    private static let patience = 60.0

    /// True when the movie carries transparency. HEVC with transparency looks like an ordinary movie to ffprobe.
    static func containsAlpha(_ url: URL) -> Bool {
        let found = Locked<Bool>(false)
        let done = DispatchSemaphore(value: 0)
        AVURLAsset(url: url).loadTracks(withMediaType: .video) { tracks, _ in
            for track in tracks ?? [] {
                // Read by key. The property's modern form needs `await`, and so a free task thread, which a caller
                // that blocks its thread may not leave. AVAssetReader stalls for good in that case (measured).
                let descriptions = track.value(forKey: "formatDescriptions") as? [CMFormatDescription] ?? []
                for description in descriptions {
                    let flag = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel)
                    if (flag as? NSNumber)?.boolValue == true { found.update { $0 = true } }
                }
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + patience) == .success else { return false }
        return found.value
    }

    /// The frames shown at the given moments (seconds), each as the reader draws it: the mean colour (R, G, B, 0...255)
    /// of every raster cell, and when that frame starts. nil where a frame cannot be had.
    static func frames(of url: URL, at seconds: [Double]) -> [DrawnFrame?] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // One at a time: asked for the same frame twice in one go, the reader refuses the second.
        return seconds.map { frame(generator, at: $0) }
    }

    private static func frame(_ generator: AVAssetImageGenerator, at seconds: Double) -> DrawnFrame? {
        let found = Locked<DrawnFrame?>(nil)
        let done = DispatchSemaphore(value: 0)
        let time = CMTime(seconds: seconds, preferredTimescale: 90_000)
        generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, image, actual, result, _ in
            if result == .succeeded, let image, actual.isNumeric, let means = cellMeans(of: image) {
                found.update { $0 = DrawnFrame(time: actual.seconds, cells: means) }
            }
            done.signal()
        }
        // The generator must stay alive until the frame has been answered.
        let finished = withExtendedLifetime(generator) { done.wait(timeout: .now() + patience) == .success }
        guard finished else { generator.cancelAllCGImageGeneration(); return nil }
        return found.value
    }

    /// The given frames by number, exactly. nil when any of them cannot be read.
    static func cells(of url: URL, frames: [Int], fps: Double) -> [[Double]]? {
        guard fps > 0, !frames.isEmpty else { return nil }
        // The middle of each frame's time on screen, so rounding cannot land on a neighbour.
        let drawn = self.frames(of: url, at: frames.map { (Double($0) + 0.5) / fps })
        guard drawn.allSatisfy({ $0 != nil }) else { return nil }
        return drawn.map { $0!.cells }
    }

    /// How far apart the two movies are drawn. nil when either cannot be read.
    static func difference(_ a: URL, _ b: URL, frames: [Int], fps: Double) -> DrawnDifference? {
        guard let x = cells(of: a, frames: frames, fps: fps), let y = cells(of: b, frames: frames, fps: fps) else { return nil }
        return difference(x, y)
    }

    static func difference(_ a: [[Double]], _ b: [[Double]]) -> DrawnDifference? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var worst = 0.0
        // Per colour channel and brightness group: the sum of the differences, and how many cells.
        let groups = Int((255 / toneStep).rounded(.down)) + 1
        var sums = [Double](repeating: 0, count: 3 * groups), counts = [Int](repeating: 0, count: 3 * groups)
        for (x, y) in zip(a, b) {
            guard x.count == y.count, !x.isEmpty, x.count % 3 == 0 else { return nil }
            for i in x.indices {
                worst = max(worst, abs(x[i] - y[i]))
                let group = (i % 3) * groups + min(groups - 1, max(0, Int(x[i] / toneStep)))
                sums[group] += y[i] - x[i]
                counts[group] += 1
            }
        }
        var tone = 0.0
        for group in sums.indices where counts[group] >= toneCells { tone = max(tone, abs(sums[group]) / Double(counts[group])) }
        return DrawnDifference(worstCell: worst, toneShift: tone)
    }

    static func cellMeans(of image: CGImage) -> [Double]? {
        var bytes = [UInt8](repeating: 0, count: raster * raster * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &bytes, width: raster, height: raster, bitsPerComponent: 8, bytesPerRow: raster * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: raster, height: raster))
        let side = raster / grid
        var sums = [Double](repeating: 0, count: grid * grid * 3)
        for y in 0..<raster {
            for x in 0..<raster {
                let cell = (y / side) * grid + x / side, at = (y * raster + x) * 4
                for c in 0..<3 { sums[cell * 3 + c] += Double(bytes[at + c]) }
            }
        }
        return sums.map { $0 / Double(side * side) }
    }
}
