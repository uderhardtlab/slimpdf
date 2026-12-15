import CoreGraphics
import Foundation
import Testing
@testable import SlimCore

/// Movie kinds that are rare in slide decks but must not come out damaged: filmed on a phone held upright,
/// made of half-pictures (interlaced), or stored with pixels that are not square.
@Suite struct MovieOddKindsTests {
    let t = TempDir("odd")
    let tools = Movies.tools

    func shrunk(_ url: URL, shown: CGSize) throws -> URL? {
        try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: t.sub("work-\(UUID().uuidString)"),
                                 shown: shown, isCancelled: { false })
    }

    /// Width, height and the shape the picture is shown in (width divided by height, pixel shape counted in).
    func shape(_ url: URL) throws -> (w: Int, h: Int, shown: Double) {
        let r = try ProcessRunner.run(tools.ffprobe, ["-v", "error", "-select_streams", "v:0", "-show_entries",
                                                      "stream=width,height,sample_aspect_ratio", "-of", "csv=p=0", url.path])
        let parts = String(decoding: r.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        let w = try #require(Int(parts[0])), h = try #require(Int(parts[1]))
        var pixel = 1.0
        if parts.count > 2 {
            let sar = parts[2].split(separator: ":").compactMap { Double($0) }
            if sar.count == 2, sar[0] > 0, sar[1] > 0 { pixel = sar[0] / sar[1] }
        }
        return (w, h, Double(w) * pixel / Double(h))
    }

    @Test func testMovieFilmedUprightStaysUprightAndUndistorted() throws {
        // Stored lying down, 1280 x 720, with a note to turn it by a quarter: shown 720 wide and 1280 high.
        let flat = Movies.make(t.url.appendingPathComponent("flat.mp4"), seconds: 1, size: "1280x720",
                               video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p"])
        let upright = t.url.appendingPathComponent("upright.mp4")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-display_rotation", "90", "-i", flat.path, "-c", "copy", upright.path])
        let p = try MovieShrinker.probe(upright, tools: tools)
        #expect(p.width == 720 && p.height == 1280)

        let out = try #require(try shrunk(upright, shown: CGSize(width: 225, height: 400)))
        let q = try MovieShrinker.probe(out, tools: tools)
        #expect(q.width == 360 && q.height == 640)
        // Same picture, the same way up, when Apple's reader draws both.
        #expect(try #require(AppleReader.difference(upright, out, frames: [5, 12], fps: 25)).isSame)
        // And not the picture of the movie lying down.
        #expect(try #require(AppleReader.difference(flat, out, frames: [5, 12], fps: 25)).isSame == false)
    }

    @Test func testMovieMadeOfHalfPicturesIsLeftAlone() throws {
        // Interlaced: every picture holds two moments, on alternating lines. Scaling it smears the two together.
        let source = Movies.make(t.url.appendingPathComponent("fields.mp4"), seconds: 1, size: "1280x720",
                                 video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p", "-flags", "+ilme+ildct", "-x264opts", "tff=1"])
        #expect(try MovieShrinker.probe(source, tools: tools).interlaced)
        #expect(try shrunk(source, shown: CGSize(width: 400, height: 225)) == nil)
        var probe = Movies.probe(1920, 1080, bitRate: 40_000_000)
        #expect(MovieShrinker.shouldAttempt(probe, target: .powerpoint, level: .balanced))
        probe.interlaced = true
        #expect(!MovieShrinker.shouldAttempt(probe, target: .powerpoint, level: .balanced))
        // An ordinary movie is not taken for one.
        let plain = Movies.make(t.url.appendingPathComponent("plain.mp4"), seconds: 1, size: "1280x720",
                                video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p"])
        #expect(try MovieShrinker.probe(plain, tools: tools).interlaced == false)
    }

    @Test func testMovieWithPixelsThatAreNotSquareKeepsItsShape() throws {
        // Old video formats: 1440 x 1080 stored, each pixel a third wider than high, shown as 1920 x 1080.
        let source = Movies.make(t.url.appendingPathComponent("wide.mp4"), seconds: 1, size: "1440x1080",
                                 video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p", "-vf", "setsar=4/3"])
        let before = try shape(source)
        #expect(abs(before.shown - 16.0 / 9.0) < 0.01)
        let out = try #require(try shrunk(source, shown: CGSize(width: 400, height: 225)))
        let after = try shape(out)
        #expect(after.w < before.w)
        #expect(abs(after.shown - before.shown) < 0.01)
        #expect(try #require(AppleReader.difference(source, out, frames: [5, 12], fps: 25)).isSame)
    }
}
