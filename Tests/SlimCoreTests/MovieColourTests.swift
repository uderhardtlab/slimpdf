import CoreGraphics
import Foundation
import Testing
@testable import SlimCore

/// What the movie looks like when Apple's reader draws it, which is how Keynote and PowerPoint show it on a Mac.
@Suite struct MovieColourTests {
    let t = TempDir("colour")
    let tools = Movies.tools
    /// Removes every colour label from an H.264 stream, like many export tools leave it.
    static let noLabels = ["-bsf:v", "h264_metadata=colour_primaries=2:transfer_characteristics=2:matrix_coefficients=2"]

    func unlabelled(_ name: String, size: String) -> URL {
        Movies.make(t.url.appendingPathComponent(name), seconds: 1, size: size,
                    video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p"] + Self.noLabels)
    }

    func shrunk(_ url: URL, target: MovieTarget = .powerpoint, shown: CGSize? = CGSize(width: 400, height: 225)) throws -> URL? {
        try MovieShrinker.shrink(url, target: target, level: .balanced, tools: tools, into: t.sub("work-\(UUID().uuidString)"),
                                 shown: shown, isCancelled: { false })
    }

    func drawnApart(_ a: URL, _ b: URL) throws -> DrawnDifference {
        try #require(AppleReader.difference(a, b, frames: [5, 12], fps: 25))
    }

    // MARK: transparency

    @Test func testHEVCWithTransparencyIsSeenAndLeftAlone() throws {
        // Apple's own see-through movie format. ffprobe calls its pixels plain "yuv420p".
        let url = t.url.appendingPathComponent("overlay.mov")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x480:rate=25",
                                              "-t", "1", "-vf", "format=bgra,colorchannelmixer=aa=0.5",
                                              "-c:v", "hevc_videotoolbox", "-alpha_quality", "0.9", "-tag:v", "hvc1", url.path])
        let p = try MovieShrinker.probe(url, tools: tools)
        #expect(p.codec == "hevc")
        #expect(p.hasAlpha)
        let work = t.sub("work")
        #expect(try MovieShrinker.shrink(url, target: .keynote(container: "mov"), level: .strong, tools: tools, into: work, isCancelled: { false }) == nil)
        #expect(try MovieShrinker.shrink(url, target: .powerpoint, level: .strong, tools: tools, into: work,
                                         shown: CGSize(width: 200, height: 150), isCancelled: { false }) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    }

    @Test func testOrdinaryMovieHasNoTransparency() throws {
        let plain = Movies.make(t.url.appendingPathComponent("plain.mp4"), seconds: 1, video: ["-c:v", "libx264", "-pix_fmt", "yuv420p"])
        #expect(try MovieShrinker.probe(plain, tools: tools).hasAlpha == false)
        #expect(AppleReader.containsAlpha(t.file("notes.mov", Array("not a movie".utf8))) == false)
    }

    // MARK: colour labels

    @Test func testProbeReadsColourLabels() throws {
        let bare = unlabelled("bare.mp4", size: "1280x720")
        let p = try MovieShrinker.probe(bare, tools: tools)
        #expect(p.colorSpace == nil && p.colorPrimaries == nil && p.colorTransfer == nil)
        let tagged = Movies.make(t.url.appendingPathComponent("tagged.mp4"), seconds: 1,
                                 video: ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-vf", "setparams=colorspace=smpte170m:color_primaries=smpte170m:color_trc=smpte170m"])
        let q = try MovieShrinker.probe(tagged, tools: tools)
        #expect(q.colorSpace == "smpte170m" && q.colorPrimaries == "smpte170m" && q.colorTransfer == "smpte170m")
    }

    @Test func testWhichUnlabelledMoviesAreTakenForHD() {
        // Measured on Apple's reader (docs/findings.md): HD when wider than 704 or higher than 576.
        for (w, h, hd) in [(1920, 1080, true), (1280, 720, true), (720, 404, true), (706, 404, true), (718, 200, true),
                           (640, 578, true), (400, 1000, true),
                           (704, 396, false), (704, 576, false), (640, 576, false), (640, 480, false), (640, 360, false)] {
            #expect(MovieShrinker.assumedHD(Movies.probe(w, h, bitRate: 1)) == hd, "\(w)x\(h)")
        }
    }

    @Test func testLabelFilter() {
        func filter(_ p: MovieProbe, _ size: (Int, Int)) -> String {
            let a = MovieShrinker.arguments(input: URL(fileURLWithPath: "/i.mp4"), output: URL(fileURLWithPath: "/o.mp4"), probe: p,
                                            target: .powerpoint, crf: 21, size: (w: size.0, h: size.1))
            guard let i = a.firstIndex(of: "-vf") else { return "" }
            return a[i + 1]
        }
        let all709 = "setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709"
        // Unlabelled HD: labelled, scaled or not.
        #expect(filter(Movies.probe(1280, 720, bitRate: 1), (640, 360)) == "scale=640:360:flags=lanczos," + all709)
        #expect(filter(Movies.probe(1280, 720, bitRate: 1), (1280, 720)) == all709)
        // Unlabelled SD: nothing is claimed.
        #expect(filter(Movies.probe(704, 396, bitRate: 1), (640, 364)) == "scale=640:364:flags=lanczos")
        #expect(filter(Movies.probe(640, 480, bitRate: 1), (640, 480)) == "")
        // Labels the movie already has are kept; only missing ones are filled in.
        var tagged = Movies.probe(1280, 720, bitRate: 1)
        tagged.colorSpace = "smpte170m"
        #expect(filter(tagged, (640, 360)) == "scale=640:360:flags=lanczos")
        var half = Movies.probe(1280, 720, bitRate: 1)
        half.colorPrimaries = "bt709"
        #expect(filter(half, (1280, 720)) == "setparams=colorspace=bt709:color_trc=bt709")
        // RGB: converted with the HD matrix and marked as sRGB brightness, so mid-tones stay where they were.
        let rgb = Movies.probe(2048, 2048, fps: 3, bitRate: 300_000_000, codec: "rawvideo", pix: "bgr24")
        #expect(filter(rgb, (640, 640)) == "scale=640:640:flags=lanczos+accurate_rnd+full_chroma_int:out_color_matrix=bt709:out_range=tv,format=yuv420p,"
                + "setparams=colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1")
        let a = MovieShrinker.arguments(input: URL(fileURLWithPath: "/i.avi"), output: URL(fileURLWithPath: "/o.mp4"), probe: rgb, target: .powerpoint, level: .gentle)
        #expect(!a.contains("-colorspace") && !a.contains("-color_trc") && !a.contains("-color_primaries"))
    }

    // MARK: drawn colours of real results

    @Test func testUnlabelledHDMovieShownSmallKeepsItsDrawnColours() throws {
        let source = unlabelled("hd.mp4", size: "1280x720")
        let out = try #require(try shrunk(source))
        let p = try MovieShrinker.probe(out, tools: tools)
        #expect(p.width == 640 && p.height == 360)
        #expect(p.colorSpace == "bt709" && p.colorPrimaries == "bt709" && p.colorTransfer == "bt709")
        #expect(try drawnApart(source, out).isSame)
    }

    @Test func testUnlabelledSDMovieStaysUnlabelledAndKeepsItsColours() throws {
        // An SD movie is at most 704 x 576, so the 640 floor never makes it smaller: it stays SD for every player.
        let source = unlabelled("sd.mp4", size: "704x396")
        let out = try #require(try shrunk(source, shown: CGSize(width: 300, height: 170)))
        let p = try MovieShrinker.probe(out, tools: tools)
        #expect(p.width == 704 && p.height == 396)
        #expect(p.colorSpace == nil && p.colorPrimaries == nil && p.colorTransfer == nil)
        #expect(try drawnApart(source, out).isSame)
    }

    @Test func testLabelledMovieKeepsItsLabelsAndColours() throws {
        let source = Movies.make(t.url.appendingPathComponent("tagged.mp4"), seconds: 1, size: "1280x720",
                                 video: ["-c:v", "libx264", "-crf", "12", "-pix_fmt", "yuv420p",
                                         "-vf", "setparams=colorspace=smpte170m:color_primaries=smpte170m:color_trc=smpte170m"])
        let out = try #require(try shrunk(source))
        let p = try MovieShrinker.probe(out, tools: tools)
        #expect(p.width == 640 && p.colorSpace == "smpte170m" && p.colorPrimaries == "smpte170m" && p.colorTransfer == "smpte170m")
        #expect(try drawnApart(source, out).isSame)
    }

    @Test func testRGBMovieKeepsItsDrawnBrightness() throws {
        // Mid-grey and dim colours are where a wrong brightness curve shows.
        let source = t.url.appendingPathComponent("raw.mov")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x480:rate=25",
                                              "-t", "1", "-vf", "eq=brightness=-0.15:saturation=0.6", "-c:v", "rawvideo", "-pix_fmt", "rgb24", source.path])
        let out = try #require(try shrunk(source, shown: nil))
        let p = try MovieShrinker.probe(out, tools: tools)
        #expect(p.colorSpace == "bt709" && p.colorPrimaries == "bt709" && p.colorTransfer == "iec61966-2-1")
        #expect(try drawnApart(source, out).isSame)
    }

    @Test func testRGBMovieAppleCannotReadIsCheckedAgainstItsOwnPixels() throws {
        // A raw AVI, like a microscope time-lapse: Apple's reader cannot open it, but its pixels are known exactly.
        let source = t.url.appendingPathComponent("stack.avi")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x480:rate=5",
                                              "-t", "2", "-vf", "eq=brightness=-0.15:saturation=0.6", "-c:v", "rawvideo", "-pix_fmt", "bgr24", source.path])
        #expect(AppleReader.cells(of: source, frames: [2], fps: 5) == nil)
        let out = try #require(try shrunk(source, shown: nil))
        let p = try MovieShrinker.probe(source, tools: tools)
        let apart = try #require(MovieShrinker.drawnDifference(source: source, encoded: out, probe: p, size: (w: 640, h: 480), tools: tools))
        #expect(apart.isSame)
    }

    @Test func testRawBGRKeptAtItsSizeIsNotTinted() throws {
        // ffmpeg's shortcut for this pixel layout reads colour from every second line. On fine coloured detail that
        // tints whole areas by a few steps, which the careful conversion does not.
        let source = t.url.appendingPathComponent("stack.avi")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x480:rate=5",
                                              "-t", "2", "-vf", "eq=brightness=-0.15:saturation=0.6", "-c:v", "rawvideo", "-pix_fmt", "bgr24", source.path])
        let p = try MovieShrinker.probe(source, tools: tools)
        let out = t.url.appendingPathComponent("out.mp4")
        try ProcessRunner.check(tools.ffmpeg, MovieShrinker.arguments(input: source, output: out, probe: p, target: .powerpoint, crf: 21, size: (w: 640, h: 480)))
        let apart = try #require(MovieShrinker.drawnDifference(source: source, encoded: out, probe: p, size: (w: 640, h: 480), tools: tools))
        #expect(apart.toneShift < 2 && apart.worstCell < 3, "\(apart)")
        // The shortcut, for comparison.
        let quick = t.url.appendingPathComponent("quick.mp4")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", source.path,
                                              "-vf", "scale=640:480:flags=lanczos:out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1",
                                              "-c:v", "libx264", "-preset", "slow", "-crf", "21", "-pix_fmt", "yuv420p", quick.path])
        let tinted = try #require(MovieShrinker.drawnDifference(source: source, encoded: quick, probe: p, size: (w: 640, h: 480), tools: tools))
        #expect(tinted.toneShift > 3 && tinted.worstCell > 4, "\(tinted)")
    }

    @Test func testStoredPixelsOfARawMovieMatchWhatAppleDraws() throws {
        // The stand-in used for movies Apple cannot open must agree with Apple where both can be had.
        let source = t.url.appendingPathComponent("raw.mov")
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x480:rate=25",
                                              "-t", "1", "-c:v", "rawvideo", "-pix_fmt", "rgb24", source.path])
        let stored = try #require(MovieShrinker.storedCells(of: source, frames: [3, 12], fps: 25, size: (w: 640, h: 480), tools: tools))
        let drawn = try #require(AppleReader.cells(of: source, frames: [3, 12], fps: 25))
        #expect(try #require(AppleReader.difference(stored, drawn)).worstCell < 0.5)
        #expect(MovieShrinker.storedCells(of: t.file("junk.avi", [1, 2, 3]), frames: [0], fps: 25, size: (w: 640, h: 480), tools: tools) == nil)
    }

    // MARK: the quality score

    @Test func testScoreComparesStoredNumbersWhateverTheLabels() throws {
        // The same pictures, once labelled and once not, must get the same score. ffmpeg would otherwise
        // convert one side's colours before comparing and report a difference that is not in the file.
        let source = unlabelled("hd.mp4", size: "1280x720")
        let plain = t.url.appendingPathComponent("plain.mp4"), labelled = t.url.appendingPathComponent("labelled.mp4")
        let common = ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", source.path, "-c:v", "libx264", "-crf", "18", "-pix_fmt", "yuv420p"]
        try ProcessRunner.check(tools.ffmpeg, common + ["-vf", "scale=640:360:flags=lanczos", plain.path])
        try ProcessRunner.check(tools.ffmpeg, common + ["-vf", "scale=640:360:flags=lanczos,setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", labelled.path])
        let a = try MovieShrinker.score(encoded: plain, source: source, size: (w: 640, h: 360), tools: tools, isCancelled: { false })
        let b = try MovieShrinker.score(encoded: labelled, source: source, size: (w: 640, h: 360), tools: tools, isCancelled: { false })
        #expect(a.mean > 0.99 && abs(a.mean - b.mean) < 0.002 && abs(a.p5 - b.p5) < 0.002)
    }

    // MARK: the check itself

    @Test func testDrawnDifferenceSeesAColourShiftAndIgnoresAGoodCopy() throws {
        let source = unlabelled("hd.mp4", size: "1280x720")
        // The mistake this check exists for: scaled below the HD line and left unlabelled.
        let wrong = t.url.appendingPathComponent("wrong.mp4"), right = t.url.appendingPathComponent("right.mp4")
        let common = ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", source.path, "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p"]
        try ProcessRunner.check(tools.ffmpeg, common + ["-vf", "scale=640:360:flags=lanczos"] + Self.noLabels + [wrong.path])
        try ProcessRunner.check(tools.ffmpeg, common + ["-vf", "scale=640:360:flags=lanczos,setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709", right.path])
        let off = try drawnApart(source, wrong)
        #expect(off.worstCell > 3 * AppleReader.cellTolerance && off.toneShift > 3 * AppleReader.toneTolerance && !off.isSame)
        #expect(try drawnApart(source, right).isSame)
        #expect(AppleReader.difference(source, t.file("junk.mp4", [1, 2, 3]), frames: [1], fps: 25) == nil)
    }

    @Test func testMovieDrawnDifferentlyIsLeftAlone() throws {
        let source = unlabelled("hd.mp4", size: "1280x720")
        let work = t.sub("work")
        let asked = Locked<Int>(0)
        let result = try MovieShrinker.shrink(source, target: .powerpoint, level: .balanced, tools: tools, into: work,
                                              shown: CGSize(width: 400, height: 225), isCancelled: { false }, score: nil,
                                              drawn: { _, _, _, _ in asked.update { $0 += 1 }; return DrawnDifference(worstCell: 40, toneShift: 0) })
        #expect(result == nil && asked.value == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
        // Not readable for the check: the other checks decide alone.
        #expect(try MovieShrinker.shrink(source, target: .powerpoint, level: .balanced, tools: tools, into: work,
                                         shown: CGSize(width: 400, height: 225), isCancelled: { false }, score: nil,
                                         drawn: { _, _, _, _ in nil }) != nil)
    }

    @Test func testEitherSignMakesMoviesDifferent() throws {
        // One cell far off, or the whole frame a little off in one colour.
        let flat = [[Double]](repeating: [Double](repeating: 100, count: 64 * 3), count: 2)
        var oneCell = flat; oneCell[1][7] += 9
        var tinted = flat; for frame in 0..<2 { for i in stride(from: 0, to: 64 * 3, by: 3) { tinted[frame][i] -= 5 } }
        #expect(AppleReader.toneTolerance < 5 && AppleReader.cellTolerance > 6)
        var noise = flat; noise[0][5] += 6; noise[1][8] -= 6
        #expect(AppleReader.difference(flat, flat) == DrawnDifference(worstCell: 0, toneShift: 0))
        #expect(try #require(AppleReader.difference(flat, oneCell)).isSame == false)
        #expect(try #require(AppleReader.difference(flat, tinted)) == DrawnDifference(worstCell: 5, toneShift: 5))
        #expect(try #require(AppleReader.difference(flat, tinted)).isSame == false)
        #expect(try #require(AppleReader.difference(flat, noise)).isSame)
        #expect(AppleReader.difference(flat, [flat[0]]) == nil)
    }

    // MARK: which frames are compared

    /// A made-up movie reader. Each movie shows 10 pictures a second; `pictures` holds them in order.
    final class Drawer: @unchecked Sendable {
        var pictures: [String: [[Double]]] = [:]
        /// Frames that cannot be decoded on their own, by number.
        var refuses: [String: (Int) -> Bool] = [:]
        var asked: [(name: String, frame: Int)] = []

        func draw(_ url: URL, _ moments: [Double]) -> [DrawnFrame?] {
            let name = url.lastPathComponent
            return moments.map { moment in
                let frame = Int((moment * 10 + 1e-9).rounded(.down))
                asked.append((name, frame))
                guard let shown = pictures[name], shown.indices.contains(frame), refuses[name]?(frame) != true else { return nil }
                return DrawnFrame(time: Double(frame) / 10, cells: shown[frame])
            }
        }
    }

    func apart(_ drawer: Drawer, _ p: MovieProbe) -> DrawnDifference? {
        MovieShrinker.drawnDifference(source: URL(fileURLWithPath: "/m/source.mp4"), encoded: URL(fileURLWithPath: "/m/copy.mp4"),
                                      probe: p, size: (w: 640, h: 480), tools: tools, draw: drawer.draw)
    }

    /// Two seconds of pictures. Each has one bright cell in its own place, so no two look alike.
    func twentyPictures(late frames: Int = 0, brighterBy extra: Double = 0) -> [[Double]] {
        (0..<20).map { number in
            var cells = [Double](repeating: 50 + extra, count: 64 * 3)
            let lit = max(0, min(19, number - frames))
            for c in 0..<3 { cells[lit * 3 + c] = 200 + extra }
            return cells
        }
    }

    var twoSeconds: MovieProbe { var p = Movies.probe(640, 480, fps: 10, bitRate: 1); p.duration = 2; return p }

    @Test func testSameMomentsOfBothMoviesAreCompared() throws {
        let d = Drawer()
        d.pictures = ["source.mp4": twentyPictures(), "copy.mp4": twentyPictures()]
        #expect(try #require(apart(d, twoSeconds)) == DrawnDifference(worstCell: 0, toneShift: 0))
        // Frames 3, 10 and 17 of each, and nothing else.
        #expect(d.asked.filter { $0.name == "source.mp4" }.map(\.frame) == [3, 10, 17])
        #expect(d.asked.filter { $0.name == "copy.mp4" }.map(\.frame) == [3, 10, 17])
    }

    @Test func testMomentsAppleCannotDecodeUseANearbyFrame() throws {
        // Seen in real decks: movies where only every second frame can be decoded on its own.
        let d = Drawer()
        d.pictures = ["source.mp4": twentyPictures(), "copy.mp4": twentyPictures()]
        d.refuses["source.mp4"] = { $0 % 2 == 1 }
        #expect(try #require(apart(d, twoSeconds)) == DrawnDifference(worstCell: 0, toneShift: 0))
        // Frames 3 and 17 were refused. Their neighbours were drawn, and the copy was asked for those same frames.
        #expect(d.asked.filter { $0.name == "source.mp4" }.map(\.frame) == [3, 10, 17, 2, 16])
        #expect(d.asked.filter { $0.name == "copy.mp4" }.map(\.frame) == [2, 10, 16])
        // Only one of the three moments can be had at all: that one is enough.
        let few = Drawer()
        few.pictures = ["source.mp4": twentyPictures(), "copy.mp4": twentyPictures()]
        few.refuses["source.mp4"] = { $0 < 14 }
        #expect(try #require(apart(few, twoSeconds)) == DrawnDifference(worstCell: 0, toneShift: 0))
        #expect(few.asked.filter { $0.name == "copy.mp4" }.map(\.frame) == [17])
    }

    @Test func testBrightnessCurveShowsEvenWhenEveryCellStaysUnderTheLimit() throws {
        // Dark footage with a few bright structures, like a fluorescence movie. A wrong brightness curve lifts the
        // bright cells a little, each by less than the limit for one cell, but all of them the same way.
        var original = [Double](repeating: 10, count: 64 * 3)
        for cell in stride(from: 0, to: 64, by: 4) { for c in 0..<3 { original[cell * 3 + c] = 100 } }
        var lifted = original, noisy = original
        for cell in stride(from: 0, to: 64, by: 4) {
            for c in 0..<3 {
                lifted[cell * 3 + c] += 6
                noisy[cell * 3 + c] += cell % 8 == 0 ? 6 : -6
            }
        }
        let curve = try #require(AppleReader.difference([original], [lifted]))
        #expect(curve == DrawnDifference(worstCell: 6, toneShift: 6))
        #expect(curve.isSame == false)
        // The same size of change without a direction is compression noise.
        #expect(try #require(AppleReader.difference([original], [noisy])) == DrawnDifference(worstCell: 6, toneShift: 0))
        // Too few cells of a brightness say nothing about a curve.
        var one = original; one[0] += 6; one[1] += 6; one[2] += 6
        #expect(try #require(AppleReader.difference([original], [one])).toneShift < 1)
    }

    @Test func testAFrameOrTwoOutOfStepIsNotADifference() throws {
        // Screen recordings have uneven frame timing; the copy can show a frame a little earlier or later.
        for late in [-2, -1, 1, 2] {
            let d = Drawer()
            d.pictures = ["source.mp4": twentyPictures(), "copy.mp4": twentyPictures(late: late)]
            #expect(try #require(apart(d, twoSeconds)) == DrawnDifference(worstCell: 0, toneShift: 0), "\(late)")
        }
        // A real colour difference is in every frame, so looking at the neighbours does not hide it.
        let tinted = Drawer()
        tinted.pictures = ["source.mp4": twentyPictures(), "copy.mp4": twentyPictures(brighterBy: 9)]
        #expect(try #require(apart(tinted, twoSeconds)) == DrawnDifference(worstCell: 9, toneShift: 9))
        // Further out of step than two frames is a difference.
        let far = Drawer()
        far.pictures = ["source.mp4": twentyPictures(), "copy.mp4": twentyPictures(late: 5)]
        #expect(try #require(apart(far, twoSeconds)).worstCell == 150)
    }

    @Test func testNoReadableOriginalOrCopyMeansCannotTell() {
        let d = Drawer()
        d.pictures = ["copy.mp4": twentyPictures()]
        #expect(apart(d, twoSeconds) == nil)
        d.pictures = ["source.mp4": twentyPictures()]
        #expect(apart(d, twoSeconds) == nil)
    }

    @Test func testReaderSaysWhichFrameItDrew() throws {
        let plain = Movies.make(t.url.appendingPathComponent("plain.mp4"), seconds: 1, video: ["-c:v", "libx264", "-pix_fmt", "yuv420p"])
        // 0.22 and 0.23 are the same frame. Asked for in one go, Apple's reader refuses the second.
        let drawn = AppleReader.frames(of: plain, at: [0.22, 0.23, 0.5])
        #expect(drawn.count == 3)
        let first = try #require(drawn[0]), again = try #require(drawn[1]), later = try #require(drawn[2])
        #expect(abs(first.time - 0.2) < 0.001 && first == again)
        #expect(abs(later.time - 0.48) < 0.001)
        #expect(first.cells.count == 64 * 3)
        #expect(AppleReader.frames(of: t.file("junk.mp4", [1, 2, 3]), at: [0.1, 0.2]) == [nil, nil])
    }

    @Test func testFramesPickedForTheCheck() {
        var p = Movies.probe(640, 480, fps: 25, bitRate: 1)
        p.duration = 4          // 100 frames
        #expect(MovieShrinker.checkFrames(p) == [15, 50, 85])
        p.fps = 2; p.duration = 1          // 2 frames
        #expect(MovieShrinker.checkFrames(p) == [0, 1])
        p.duration = 0.4                   // a single frame
        #expect(MovieShrinker.checkFrames(p) == [0])
    }
}
