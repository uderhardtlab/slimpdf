import Foundation
import Testing
@testable import SlimCore

enum Movies {
    static let tools = try! Tools.locate()

    /// Makes a short test movie with ffmpeg's built-in test pattern.
    @discardableResult
    static func make(_ url: URL, seconds: Double = 2, size: String = "640x480", fps: Int = 25, video: [String], audio: [String] = []) -> URL {
        var args = ["-hide_banner", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=\(size):rate=\(fps)"]
        if !audio.isEmpty { args += ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100"] }
        args += ["-t", String(seconds)] + video + audio + [url.path]
        try! ProcessRunner.check(tools.ffmpeg, args)
        return url
    }

    static func probe(_ w: Int, _ h: Int, fps: Double = 30, bitRate: Int64, codec: String = "h264", pix: String = "yuv420p",
                      videoStreams: Int = 1, transfer: String? = nil) -> MovieProbe {
        MovieProbe(width: w, height: h, fps: fps, duration: 10, codec: codec, pixelFormat: pix, bitRate: bitRate,
                   videoStreams: videoStreams, hasAudio: false, audioCodec: nil, colorTransfer: transfer, madeBySlim: false)
    }
}

@Suite struct MovieShrinkerTests {
    let t = TempDir()
    let tools = Movies.tools

    @Test func testTargetSizeCapsLongEdgeEvenNoUpscale() {
        func size(_ w: Int, _ h: Int, _ l: Level) -> [Int] { let s = MovieShrinker.targetSize(Movies.probe(w, h, bitRate: 1), level: l); return [s.w, s.h] }
        #expect(size(3840, 2160, .balanced) == [1920, 1080])
        #expect(size(1280, 720, .balanced) == [1280, 720])
        #expect(size(3840, 2160, .gentle) == [3840, 2160])
        #expect(size(3840, 2160, .strong) == [1280, 720])
        #expect(size(3840, 2160, .smallest) == [960, 540])
        #expect(size(1950, 1008, .balanced) == [1920, 992])
        #expect(size(1080, 1920, .strong) == [720, 1280])
        #expect(size(1281, 721, .gentle) == [1280, 720])
    }

    @Test func testShownSizeScalesDownWithAFloorAndNeverUp() {
        func size(_ w: Int, _ h: Int, _ l: Level, _ shown: CGSize?) -> [Int] {
            let s = MovieShrinker.targetSize(Movies.probe(w, h, bitRate: 1), level: l, shown: shown); return [s.w, s.h]
        }
        // Shown at 800 x 450 pixels: the movie covers that box, even numbers.
        #expect(size(1920, 1080, .balanced, CGSize(width: 800, height: 450)) == [800, 450])
        // A tall frame around a wide movie: the movie must still cover the frame's height.
        #expect(size(1920, 1080, .balanced, CGSize(width: 400, height: 720)) == [1280, 720])
        // Shown tiny: never below 640 on the long side.
        #expect(size(1920, 1080, .balanced, CGSize(width: 340, height: 224)) == [640, 360])
        #expect(size(1080, 1920, .balanced, CGSize(width: 100, height: 100)) == [360, 640])
        // A movie smaller than the floor or than its frame is never enlarged.
        #expect(size(480, 360, .balanced, CGSize(width: 100, height: 100)) == [480, 360])
        #expect(size(640, 480, .balanced, CGSize(width: 2000, height: 1500)) == [640, 480])
        // Less than 10 percent to gain: the size is kept.
        #expect(size(1280, 720, .balanced, CGSize(width: 1200, height: 675)) == [1280, 720])
        // The level's own cap still applies, whichever is smaller wins.
        #expect(size(3840, 2160, .strong, CGSize(width: 3000, height: 1600)) == [1280, 720])
        #expect(size(3840, 2160, .gentle, CGSize(width: 1000, height: 562)) == [1000, 562])
        #expect(size(3840, 2160, .balanced, nil) == [1920, 1080])
    }

    @Test func testShownSmallMakesAnEfficientMovieWorthAnAttempt() {
        let lean = Movies.probe(1920, 1080, bitRate: 1_000_000)
        #expect(!MovieShrinker.shouldAttempt(lean, target: .powerpoint, level: .balanced))
        #expect(MovieShrinker.shouldAttempt(lean, target: .powerpoint, level: .balanced, shown: CGSize(width: 600, height: 340)))
    }

    @Test func testArgumentsPowerPoint() {
        let p = Movies.probe(3840, 2160, bitRate: 40_000_000)
        let a = MovieShrinker.arguments(input: URL(fileURLWithPath: "/in/a b.avi"), output: URL(fileURLWithPath: "/out/x.mp4"), probe: p, target: .powerpoint, level: .balanced)
        #expect(a.contains("libx264") && a.contains("yuv420p") && a.contains("+faststart"))
        #expect(a[a.firstIndex(of: "-crf")! + 1] == "21")
        #expect(a[a.firstIndex(of: "-f")! + 1] == "mp4")
        #expect(a.contains { $0.hasPrefix("scale=1920:1080") })
        #expect(a[a.firstIndex(of: "-i")! + 1] == "/in/a b.avi")
        #expect(a.last == "/out/x.mp4")
        #expect(a[a.firstIndex(of: "-c:a")! + 1] == "aac")
    }

    @Test func testArgumentsUseEachLevelsCRFAndSkipScaleWhenSizeIsKept() {
        let p = Movies.probe(960, 540, bitRate: 20_000_000)      // no level makes this size smaller
        for (level, crf) in [(Level.gentle, "18"), (.balanced, "21"), (.strong, "24"), (.smallest, "27")] {
            let a = MovieShrinker.arguments(input: URL(fileURLWithPath: "/i.mp4"), output: URL(fileURLWithPath: "/o.mp4"), probe: p, target: .powerpoint, level: level)
            #expect(a[a.firstIndex(of: "-crf")! + 1] == crf)
            #expect(!a.contains { $0.hasPrefix("scale=") })
        }
    }

    @Test func testArgumentsKeynoteKeepContainerAndCopyAAC() {
        var p = Movies.probe(1280, 720, bitRate: 20_000_000)
        p.hasAudio = true; p.audioCodec = "aac"
        let mov = MovieShrinker.arguments(input: URL(fileURLWithPath: "/i.mov"), output: URL(fileURLWithPath: "/o.mov"), probe: p, target: .keynote(container: "mov"), level: .balanced)
        #expect(mov[mov.firstIndex(of: "-f")! + 1] == "mov")
        #expect(mov[mov.firstIndex(of: "-c:a")! + 1] == "copy")
        #expect(mov.contains("libx264"))
    }

    @Test func testM4VUsesMP4Muxer() {
        let p = Movies.probe(1280, 720, bitRate: 20_000_000)
        let a = MovieShrinker.arguments(input: URL(fileURLWithPath: "/i.m4v"), output: URL(fileURLWithPath: "/o.m4v"), probe: p, target: .keynote(container: "m4v"), level: .balanced)
        #expect(a[a.firstIndex(of: "-f")! + 1] == "mp4")
    }

    @Test func testRGBSourcesAreTaggedBT709() {
        let p = Movies.probe(2048, 2048, fps: 3, bitRate: 300_000_000, codec: "rawvideo", pix: "bgr24")
        let a = MovieShrinker.arguments(input: URL(fileURLWithPath: "/i.avi"), output: URL(fileURLWithPath: "/o.mp4"), probe: p, target: .powerpoint, level: .gentle)
        #expect(a.contains { $0.contains("out_color_matrix=bt709") })
        // The labels ride on the frames (setparams). As output options they would change the pixel values.
        #expect(a.contains { $0.contains("setparams=colorspace=bt709") } && !a.contains("-colorspace"))
    }

    @Test func testAlreadyEfficientMovieNotAttempted() {
        // 1280x720 at 30 fps: 0.05 bits per pixel per frame is about 1.38 Mbit/s.
        #expect(MovieShrinker.shouldAttempt(Movies.probe(1280, 720, bitRate: 1_200_000), target: .powerpoint, level: .balanced) == false)
        #expect(MovieShrinker.shouldAttempt(Movies.probe(1280, 720, bitRate: 8_000_000), target: .powerpoint, level: .balanced))
        // Low bit rate but bigger than the level allows: still worth downscaling.
        #expect(MovieShrinker.shouldAttempt(Movies.probe(3840, 2160, bitRate: 9_000_000), target: .powerpoint, level: .balanced))
    }

    @Test func testAlphaSeveralStreamsAndHDRAreNotAttempted() {
        #expect(MovieShrinker.shouldAttempt(Movies.probe(1280, 720, bitRate: 80_000_000, codec: "prores", pix: "yuva444p10le"), target: .powerpoint, level: .balanced) == false)
        #expect(MovieShrinker.shouldAttempt(Movies.probe(1280, 720, bitRate: 80_000_000, videoStreams: 2), target: .powerpoint, level: .balanced) == false)
        #expect(MovieShrinker.shouldAttempt(Movies.probe(1280, 720, bitRate: 80_000_000, codec: "hevc", pix: "yuv420p10le", transfer: "arib-std-b67"), target: .keynote(container: "mov"), level: .balanced) == false)
        #expect(MovieShrinker.shouldAttempt(Movies.probe(1280, 720, bitRate: 80_000_000, codec: "prores", pix: "yuv422p10le"), target: .keynote(container: "mov"), level: .balanced))
        #expect(Movies.probe(1, 1, bitRate: 1, pix: "yuv422p10le").isTenBit)
        #expect(Movies.probe(1, 1, bitRate: 1, pix: "yuv420p").isTenBit == false)
        #expect(Movies.probe(1, 1, bitRate: 1, pix: "rgba").hasAlpha)
    }

    @Test func testProbeReadsARealFile() throws {
        let url = Movies.make(t.url.appendingPathComponent("a.avi"), video: ["-c:v", "mpeg4", "-q:v", "2"], audio: ["-c:a", "pcm_s16le"])
        let p = try MovieShrinker.probe(url, tools: tools)
        #expect(p.width == 640 && p.height == 480)
        #expect(p.fps == 25)
        #expect(abs(p.duration - 2) < 0.1)
        #expect(p.codec == "mpeg4")
        #expect(p.videoStreams == 1)
        #expect(p.hasAudio && p.audioCodec == "pcm_s16le")
        #expect(p.bitRate > 100_000)
        #expect(p.hasAlpha == false)
    }

    @Test func testProbeOfNonMovieThrows() {
        let junk = t.file("junk.mp4", [UInt8](repeating: 3, count: 4000))
        #expect(throws: SlimError.self) { try MovieShrinker.probe(junk, tools: tools) }
    }

    @Test func testPowerPointResultIsH264MP4SameDurationAndFPS() throws {
        let url = Movies.make(t.url.appendingPathComponent("clip one.avi"), video: ["-c:v", "mpeg4", "-q:v", "2"], audio: ["-c:a", "pcm_s16le"])
        let out = try #require(try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: t.sub("work"), isCancelled: { false }))
        #expect(out.pathExtension == "mp4")
        let before = try MovieShrinker.probe(url, tools: tools), after = try MovieShrinker.probe(out, tools: tools)
        #expect(after.codec == "h264" && after.pixelFormat == "yuv420p")
        #expect(abs(after.duration - before.duration) < 0.05)
        #expect(after.fps == before.fps)
        #expect(after.audioCodec == "aac")
        #expect(Double(size(out)) <= 0.9 * Double(size(url)))
        #expect(MediaSniffer.type(of: out) == .movie)
    }

    @Test func testKeynoteResultKeepsItsContainer() throws {
        let url = Movies.make(t.url.appendingPathComponent("clip.mov"), size: "320x240", video: ["-c:v", "prores_ks", "-profile:v", "2"])
        let out = try #require(try MovieShrinker.shrink(url, target: .keynote(container: "mov"), level: .balanced, tools: tools, into: t.sub("work"), isCancelled: { false }))
        #expect(out.pathExtension == "mov")
        let after = try MovieShrinker.probe(out, tools: tools)
        #expect(after.codec == "h264" && after.pixelFormat == "yuv420p")
        let brand = try FileHandle(forReadingFrom: out).read(upToCount: 12)!
        #expect(String(decoding: brand.suffix(4), as: UTF8.self) == "qt  ")
    }

    @Test func testMovieMadeBySlimIsNotAttemptedAgain() throws {
        for (name, target) in [("a.mov", MovieTarget.keynote(container: "mov")), ("b.m4v", .keynote(container: "m4v"))] {
            let url = Movies.make(t.url.appendingPathComponent(name), seconds: 1, size: "320x240", video: ["-c:v", "mpeg4", "-q:v", "2"])
            #expect(try MovieShrinker.probe(url, tools: tools).madeBySlim == false)
            let out = try #require(try MovieShrinker.shrink(url, target: target, level: .gentle, tools: tools, into: t.sub("w-" + name), isCancelled: { false }))
            let p = try MovieShrinker.probe(out, tools: tools)
            #expect(p.madeBySlim, "\(name)")
            #expect(MovieShrinker.shouldAttempt(p, target: target, level: .strong) == false)
        }
    }

    @Test func testAlphaMovieLeftAlone() throws {
        let url = Movies.make(t.url.appendingPathComponent("overlay.mov"), seconds: 1, size: "320x240",
                              video: ["-vf", "format=yuva444p10le", "-c:v", "prores_ks", "-profile:v", "4444", "-pix_fmt", "yuva444p10le"])
        #expect(try MovieShrinker.probe(url, tools: tools).hasAlpha)
        let work = t.sub("work")
        #expect(try MovieShrinker.shrink(url, target: .keynote(container: "mov"), level: .strong, tools: tools, into: work, isCancelled: { false }) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func testGuardFailureRetriesOnceThenKeepsOriginal() throws {
        // Already H.264: the second try is nowhere near half the size, so a finer third one could not pay off.
        let url = Movies.make(t.url.appendingPathComponent("a.mp4"), seconds: 1, size: "320x240", video: ["-c:v", "libx264", "-crf", "20", "-pix_fmt", "yuv420p"])
        let work = t.sub("work")
        var crfs: [String] = []
        let out = try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: work, isCancelled: { false },
                                           score: { encoded, _, _, _ in
            let a = try ProcessRunner.check(Movies.tools.ffprobe, ["-v", "error", "-show_entries", "format_tags=comment", "-of", "csv=p=0", encoded.path])
            crfs.append(String(decoding: a, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            return MovieScore(mean: 0.5, p5: 0.4)
        })
        #expect(out == nil)
        #expect(crfs == ["slim crf 21", "slim crf 18"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func testAFailedTryUnderHalfTheSizeLeavesRoomForOneFinerTry() throws {
        // A heavy source made much smaller: the second try fails the check at a fraction of the size.
        let url = Movies.make(t.url.appendingPathComponent("a.avi"), seconds: 1, size: "640x480", video: ["-c:v", "mpeg4", "-q:v", "2"])
        let work = t.sub("work")
        var crfs: [String] = []
        let out = try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: work, shown: CGSize(width: 320, height: 240),
                                           isCancelled: { false }, score: { encoded, _, _, _ in
            let a = try ProcessRunner.check(Movies.tools.ffprobe, ["-v", "error", "-show_entries", "format_tags=comment", "-of", "csv=p=0", encoded.path])
            crfs.append(String(decoding: a, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            return MovieScore(mean: 0.5, p5: 0.4)
        })
        #expect(out == nil, "three tries at most")
        #expect(crfs == ["slim crf 21", "slim crf 18", "slim crf 15"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func testAFinerThirdTryThatPassesIsKept() throws {
        let url = Movies.make(t.url.appendingPathComponent("a.avi"), seconds: 1, size: "640x480", video: ["-c:v", "mpeg4", "-q:v", "2"])
        var calls = 0
        let out = try #require(try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: t.sub("work"),
                                                        shown: CGSize(width: 320, height: 240), isCancelled: { false },
                                                        score: { _, _, _, _ in calls += 1; return calls < 3 ? MovieScore(mean: 0.5, p5: 0.4) : MovieScore(mean: 0.99, p5: 0.99) },
                                                        drawn: { _, _, _, _ in nil }))
        #expect(calls == 3)
        let mark = try ProcessRunner.check(tools.ffprobe, ["-v", "error", "-show_entries", "format_tags=comment", "-of", "csv=p=0", out.path])
        #expect(String(decoding: mark, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "slim crf 15")
    }

    @Test func testGuardPassOnRetryKeepsTheRetry() throws {
        let url = Movies.make(t.url.appendingPathComponent("a.avi"), seconds: 1, size: "320x240", video: ["-c:v", "mpeg4", "-q:v", "2"])
        var calls = 0
        let out = try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: t.sub("work"), isCancelled: { false },
                                           score: { _, _, _, _ in calls += 1; return calls == 1 ? MovieScore(mean: 0.5, p5: 0.4) : MovieScore(mean: 0.99, p5: 0.99) })
        #expect(out != nil)
        #expect(calls == 2)
    }

    @Test func testRealScoreOfAGoodEncodePassesAndOfABadOneFails() throws {
        let url = Movies.make(t.url.appendingPathComponent("a.avi"), seconds: 1, size: "320x240", video: ["-c:v", "mpeg4", "-q:v", "2"])
        let p = try MovieShrinker.probe(url, tools: tools)
        let good = Movies.make(t.url.appendingPathComponent("good.mp4"), seconds: 1, size: "320x240", video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p"])
        let bad = Movies.make(t.url.appendingPathComponent("bad.mp4"), seconds: 1, size: "320x240", video: ["-c:v", "libx264", "-crf", "48", "-pix_fmt", "yuv420p"])
        let sGood = try MovieShrinker.score(encoded: good, source: url, size: (320, 240), tools: tools, isCancelled: { false })
        let sBad = try MovieShrinker.score(encoded: bad, source: url, size: (320, 240), tools: tools, isCancelled: { false })
        _ = p
        #expect(MovieShrinker.passes(sGood, .balanced), "good \(sGood)")
        for level in Level.allCases { #expect(MovieShrinker.passes(sBad, level) == false, "bad \(sBad) at \(level)") }
        #expect(sGood.p5 <= sGood.mean)
    }

    @Test func testCancelStopsAndLeavesNoOutput() throws {
        let url = Movies.make(t.url.appendingPathComponent("long.avi"), seconds: 20, size: "1280x720", video: ["-c:v", "mpeg4", "-q:v", "3"])
        let work = t.sub("work")
        let start = Date()
        #expect(throws: SlimError.cancelled) {
            try MovieShrinker.shrink(url, target: .powerpoint, level: .balanced, tools: tools, into: work, isCancelled: { Date().timeIntervalSince(start) > 0.4 })
        }
        #expect(Date().timeIntervalSince(start) < 10)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func testNotTenPercentSmallerKeepsOriginal() throws {
        // A source that is already lean H.264 but above the "not attempted" cutoff.
        let url = Movies.make(t.url.appendingPathComponent("lean.mp4"), seconds: 2, size: "320x240", video: ["-c:v", "libx264", "-crf", "23", "-pix_fmt", "yuv420p"])
        let work = t.sub("work")
        let out = try MovieShrinker.shrink(url, target: .powerpoint, level: .gentle, tools: tools, into: work, isCancelled: { false },
                                           score: { _, _, _, _ in MovieScore(mean: 1, p5: 1) })
        #expect(out == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }
}
