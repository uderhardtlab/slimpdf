import CoreGraphics
import Foundation
import Testing
@testable import SlimCore

/// Not a pass/fail test. Prints what the shrinker does to real pictures.
/// Run with SLIM_CALIBRATE_DIR=<folder> SLIM_CALIBRATE_EDGE=<pixels> swift test -c release --filter Calibration
@Suite struct CalibrationTests {
    @Test func printOutcomeForRealPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SLIM_CALIBRATE_DIR"] else { return }
        let edge = Double(ProcessInfo.processInfo.environment["SLIM_CALIBRATE_EDGE"] ?? "2880") ?? 2880
        let format: TargetFormat = ProcessInfo.processInfo.environment["SLIM_CALIBRATE_JPEG"] == "1" ? .jpegIfPhotoLike : .sameAsSource
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { [.jpeg, .png, .tiff].contains(MediaSniffer.type(of: $0)) }
            .sorted { size($0) > size($1) }.prefix(Int(ProcessInfo.processInfo.environment["SLIM_CALIBRATE_N"] ?? "14") ?? 14)
        for f in files {
            guard let img = ImageCodec.decode(try Data(contentsOf: f)) else { continue }
            let long = Double(max(img.width, img.height)), scale = min(1, edge / long)
            let needed = CGSize(width: Double(img.width) * scale, height: Double(img.height) * scale)
            var line = "\(f.lastPathComponent.prefix(34).padding(toLength: 34, withPad: " ", startingAt: 0)) \(MediaSniffer.type(of: f)) \(img.width)x\(img.height) \(img.bitsPerComponent)bit \(ByteFormat.string(size(f)))"
            for level in Level.allCases {
                let t0 = Date()
                let out = ImageShrinker.shrink(f, needed: needed, format: format, level: level)
                let dt = String(format: "%.1fs", Date().timeIntervalSince(t0))
                if let out, let back = ImageCodec.decode(out.data) {
                    let ref = ImageShrinker.render(img, size: CGSize(width: back.width, height: back.height), keepAlpha: false)!
                    let s = QualityGuard.compare(ref, back)
                    line += " | \(level.rawValue.prefix(3)) \(out.type) \(back.width)px \(ByteFormat.string(Int64(out.data.count))) \(String(format: "%.3f/%.3f", s.mean, s.worst)) \(dt)"
                } else { line += " | \(level.rawValue.prefix(3)) kept \(dt)" }
            }
            print("CAL " + line)
        }
    }

    @Test func printEveryJPEGTry() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_CALIBRATE_FILE"] else { return }
        let img = try #require(ImageCodec.decode(try Data(contentsOf: URL(fileURLWithPath: path))))
        let ref = try #require(ImageShrinker.render(img, size: CGSize(width: img.width, height: img.height), keepAlpha: false))
        print("CAL source \(img.width)x\(img.height) space \(String(describing: img.colorSpace?.name)) model \(String(describing: img.colorSpace?.model.rawValue))")
        for q in [0.72, 0.82, 0.87, 0.92, 0.95, 1.0] {
            for full in [false, true] {
                guard let d = ImageCodec.jpeg(ref, quality: q, fullChroma: full), let back = ImageCodec.decode(d) else { print("CAL q\(q) encode failed"); continue }
                let s = QualityGuard.compare(ref, back)
                print("CAL q\(q) full=\(full) \(ByteFormat.string(Int64(d.count))) mean \(String(format: "%.4f", s.mean)) worst \(String(format: "%.4f", s.worst))")
            }
        }
    }

    /// SLIM_ZIP_ROUNDTRIP=<file>: unpack and repack a real file, then say whether the bytes are the same.
    @Test func zipRoundTripOfARealFile() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_ZIP_ROUNDTRIP"] else { return }
        let t = TempDir("roundtrip"), src = URL(fileURLWithPath: path)
        var t0 = Date()
        let entries = try ZipArchive.list(src)
        try ZipArchive.extract(src, to: t.sub("x"))
        print("CAL \(entries.count) entries, extract \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        t0 = Date()
        let again = t.url.appendingPathComponent("again." + src.pathExtension)
        try ZipArchive.create(from: t.url.appendingPathComponent("x"), entries: entries, to: again)
        print("CAL create \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, sizes \(size(src)) -> \(size(again))")
        let same = try ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/cmp"), ["-s", src.path, again.path]).status == 0
        let ok = try ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-tqq", again.path]).status == 0
        print("CAL byte-identical: \(same); unzip test ok: \(ok)")
    }

    /// SLIM_PPTX_ROOT=<unpacked pptx folder>: print the needed size of every media file next to its real size.
    @Test func printNeededPixelsOfARealDeck() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_PPTX_ROOT"] else { return }
        let package = try PPTXPackage(root: URL(fileURLWithPath: path))
        let need = PPTXGeometry.neededPixels(package: package, ppi: 220)
        print("CAL slide \(package.slideSizeEMU) EMU, \(package.partsWithRelationships().count) parts with relationships")
        for m in package.mediaFiles() {
            let u = package.root.appendingPathComponent(m)
            let img = (try? Data(contentsOf: u)).flatMap { ImageCodec.decode($0) }
            let real = img.map { "\($0.width)x\($0.height)" } ?? "(not a picture)"
            let n = need[m].map { "\(Int($0.width))x\(Int($0.height))" } ?? "none"
            print("CAL \(m.padding(toLength: 28, withPad: " ", startingAt: 0)) \(ByteFormat.string(size(u)).padding(toLength: 8, withPad: " ", startingAt: 0)) real \(real.padding(toLength: 12, withPad: " ", startingAt: 0)) needed at 220 ppi \(n)")
        }
    }

    /// SLIM_KEYNOTE_ROOT=<unpacked deck: the folder that holds Index/> SLIM_KEYNOTE_DATA=<its Data folder> [SLIM_KEYNOTE_N=40]:
    /// print how large the deck shows each media file, next to the file's real pixels (docs/findings.md, "S5").
    @Test func printLayoutOfARealKeynoteDeck() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["SLIM_KEYNOTE_ROOT"], let dataPath = env["SLIM_KEYNOTE_DATA"] else { return }
        guard let layout = KeynoteLayout.read(indexRoot: URL(fileURLWithPath: root)) else { print("CAL the index cannot be read with certainty: caps only"); return }
        let data = URL(fileURLWithPath: dataPath)
        let names = try FileManager.default.contentsOfDirectory(atPath: dataPath).filter { !$0.hasPrefix(".") && !KeynotePackage.isSmallCopy($0) }
        print("CAL slide \(Int(layout.slideSize.width))x\(Int(layout.slideSize.height)) points, \(layout.sizedFiles) files in the index have a size")
        var sized: Int64 = 0, unsized: Int64 = 0, sizedCount = 0, unsizedCount = 0
        var lines: [(Int64, String)] = []
        for name in names {
            let url = data.appendingPathComponent(name)
            let type = MediaSniffer.type(of: url)
            guard [.jpeg, .png, .tiff, .movie].contains(type), let digest = KeynoteHandler.sha1(of: url) else { continue }
            let bytes = size(url)
            let points = layout.shownPoints(name, digest: digest), need = layout.neededPixels(name, digest: digest, longEdge: 2880)
            if need == nil { unsized += bytes; unsizedCount += 1 } else { sized += bytes; sizedCount += 1 }
            let real = ImageShrinker.pixelSize(of: url).map { "\(Int($0.width))x\(Int($0.height))" } ?? "(movie)"
            let p = points.map { String(format: "%.0fx%.0f pt", $0.width, $0.height) } ?? "cannot tell"
            let n = need.map { "\(Int($0.width))x\(Int($0.height))" } ?? "cap"
            lines.append((bytes, "\(name.prefix(44).padding(toLength: 44, withPad: " ", startingAt: 0)) \(ByteFormat.string(bytes).padding(toLength: 8, withPad: " ", startingAt: 0)) real \(real.padding(toLength: 11, withPad: " ", startingAt: 0)) shown \(p.padding(toLength: 14, withPad: " ", startingAt: 0)) needs \(n)"))
        }
        for line in lines.sorted(by: { $0.0 > $1.0 }).prefix(Int(env["SLIM_KEYNOTE_N"] ?? "40") ?? 40) { print("CAL " + line.1) }
        print("CAL pictures and movies with a size: \(sizedCount) (\(ByteFormat.string(sized))), without: \(unsizedCount) (\(ByteFormat.string(unsized)))")
    }

    /// SLIM_TRY_FILE=<deck or pdf> SLIM_TRY_OUT=<folder> [SLIM_TRY_LEVEL=balanced]: run the real handler and print what it did.
    @Test func tryARealFile() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_TRY_FILE"], let outDir = ProcessInfo.processInfo.environment["SLIM_TRY_OUT"] else { return }
        let level = Level(rawValue: ProcessInfo.processInfo.environment["SLIM_TRY_LEVEL"] ?? "balanced") ?? .balanced
        let input = URL(fileURLWithPath: path)
        let work = TempDir("try")
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        let output = URL(fileURLWithPath: outDir).appendingPathComponent(input.deletingPathExtension().lastPathComponent + "-\(level.rawValue)." + input.pathExtension)
        try? FileManager.default.removeItem(at: output)
        let context = HandlerContext(level: level, tools: try Tools.locate(), workFolder: work.url)
        let t0 = Date()
        let report: Report
        switch FileKind.detect(input) {
        case .pptx: report = try PPTXHandler.shrink(input: input, output: output, context: context)
        case .keynote: report = try KeynoteHandler.shrink(input: input, output: output, context: context)
        case .pdf:
            report = try PDFHandler.shrink(input: input, output: output, context: context)
            if !report.alreadySmall {
                let s = try PDFCompare.compare(input, output)
                print("CAL pages: mean \(String(format: "%.4f", s.mean)) worst \(String(format: "%.4f", s.worst)), text same: \(PDFs.text(input) == PDFs.text(output))")
            }
        default: print("CAL no handler yet for \(input.pathExtension)"); return
        }
        let old = treeSize(input), new = treeSize(output)
        print("CAL \(input.lastPathComponent) at \(level.rawValue): \(ByteFormat.string(old)) -> \(ByteFormat.string(new)) \(ByteFormat.percentSaved(old: old, new: new)) in \(Int(Date().timeIntervalSince(t0))) s")
        for line in report.plainSummary() { print("CAL   " + line) }
        for item in report.items.sorted(by: { $0.oldBytes > $1.oldBytes }).prefix(14) {
            print("CAL   \(item.name.padding(toLength: 22, withPad: " ", startingAt: 0)) \(ByteFormat.string(item.oldBytes).padding(toLength: 8, withPad: " ", startingAt: 0)) -> \(ByteFormat.string(item.newBytes).padding(toLength: 8, withPad: " ", startingAt: 0)) \(item.action)")
        }
    }

    /// SLIM_MOVIE=<file> [SLIM_TRY_LEVEL] [SLIM_MOVIE_TARGET=powerpoint|mov|mp4]: say why a movie is or is not shrunk.
    @Test func explainAMovie() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_MOVIE"] else { return }
        let level = Level(rawValue: ProcessInfo.processInfo.environment["SLIM_TRY_LEVEL"] ?? "balanced") ?? .balanced
        let t = ProcessInfo.processInfo.environment["SLIM_MOVIE_TARGET"] ?? "powerpoint"
        let target: MovieTarget = t == "powerpoint" ? .powerpoint : .keynote(container: t)
        let tools = try Tools.locate(), url = URL(fileURLWithPath: path), work = TempDir("movie")
        let p = try MovieShrinker.probe(url, tools: tools)
        let size = MovieShrinker.targetSize(p, level: level)
        let bpp = Double(p.bitRate) / (Double(p.width * p.height) * p.fps)
        print("CAL \(url.lastPathComponent): \(p.codec) \(p.pixelFormat) \(p.width)x\(p.height) \(p.fps) fps \(Int(p.duration)) s, \(p.bitRate / 1000) kbit/s, \(String(format: "%.3f", bpp)) bits/pixel/frame, streams \(p.videoStreams), alpha \(p.hasAlpha), hdr \(p.isHDR), bySlim \(p.madeBySlim)")
        print("CAL   target \(size.w)x\(size.h), attempt: \(MovieShrinker.shouldAttempt(p, target: target, level: level))")
        for attempt in 0..<2 {
            let crf = level.settings.crfH264 - 3 * attempt
            let out = work.url.appendingPathComponent("a\(attempt).\(target.fileExtension)")
            let run = try ProcessRunner.run(tools.ffmpeg, MovieShrinker.arguments(input: url, output: out, probe: p, target: target, crf: crf, size: size))
            guard run.status == 0 else { print("CAL   crf \(crf): encoder failed: \(run.stderr.suffix(300))"); continue }
            let s = try MovieShrinker.score(encoded: out, source: url, size: size, tools: tools, isRGB: p.isRGB, isCancelled: { false })
            print("CAL   crf \(crf): \(ByteFormat.string(self.size(url))) -> \(ByteFormat.string(self.size(out))), score mean \(String(format: "%.4f", s.mean)) p5 \(String(format: "%.4f", s.p5)), passes \(MovieShrinker.passes(s, level))")
        }
    }

    /// SLIM_MAKE_FIXTURES=<folder>: write the PDF test fixtures there, to poke at them by hand.
    @Test func writeFixtures() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_MAKE_FIXTURES"] else { return }
        let dir = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = PDFs.pictureHeavy(dir.appendingPathComponent("heavy.pdf"))
        let chart = Pictures.make(2400, 1800) { x, y in
            if x < 1200 && y < 900 { return (30, 60, 200, 255) }
            return (x / 300 + y / 300) % 2 == 0 ? (255, 255, 255, 255) : (220, 40, 40, 255)
        }
        PDFs.make(dir.appendingPathComponent("flat.pdf"), [PDFs.Page(text: "Chart", pictures: [PDFs.Placement(image: chart, rect: CGRect(x: 40, y: 100, width: 144, height: 108))])])
    }

    /// SLIM_PDF_INVENTORY=<file>: list the pictures a PDF shows.
    @Test func listPicturesOfAPDF() throws {
        guard let path = ProcessInfo.processInfo.environment["SLIM_PDF_INVENTORY"] else { return }
        let work = TempDir("inv")
        let all = try PDFHandler.inventory(URL(fileURLWithPath: path), tools: try Tools.locate(), workFolder: work.url)
        print("CAL \(all.count) pictures, \(ByteFormat.string(Int64(all.reduce(0) { $0 + $1.bytes }))) in all; skipped: \(Dictionary(grouping: all.compactMap(\.skip), by: { $0 }).mapValues(\.count))")
        for p in all.sorted(by: { $0.bytes > $1.bytes }).prefix(25) {
            print("CAL   obj \(p.obj) \(p.w)x\(p.h) \(p.ppi) ppi \(p.filter) comps \(p.comps) \(ByteFormat.string(Int64(p.bytes))) skip \(p.skip ?? "-")")
        }
    }

    /// Prints how differently Apple's reader draws real movies and their shrunk copies (docs/findings.md, "Movie colours").
    /// Expects <folder>/<deck>/orig and <folder>/<deck>/<copy> holding the movies taken out of a deck and of its copy.
    /// Run with SLIM_CALIBRATE_MOVIES=<folder> [SLIM_CALIBRATE_COPY=small] swift test --filter printDrawnDifferenceForRealMovies
    @Test func printDrawnDifferenceForRealMovies() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SLIM_CALIBRATE_MOVIES"] else { return }
        let copyName = env["SLIM_CALIBRATE_COPY"] ?? "small"
        let fm = FileManager.default
        func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }
        var tally: [String: Int] = [:]
        for deck in try fm.contentsOfDirectory(atPath: dir).sorted() {
            let orig = URL(fileURLWithPath: dir).appendingPathComponent(deck).appendingPathComponent("orig")
            let copy = URL(fileURLWithPath: dir).appendingPathComponent(deck).appendingPathComponent(copyName)
            guard let names = try? fm.contentsOfDirectory(atPath: orig.path), let copies = try? fm.contentsOfDirectory(atPath: copy.path) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") {
                let a = orig.appendingPathComponent(name)
                guard MediaSniffer.type(of: a) == .movie else { continue }
                func note(_ verdict: String, _ detail: String = "") {
                    tally[verdict, default: 0] += 1
                    print("CAL \(deck.prefix(12)) \(name.prefix(40).padding(toLength: 40, withPad: " ", startingAt: 0)) \(verdict) \(detail)")
                }
                guard let other = copies.first(where: { stem($0) == stem(name) }) else { note("no copy"); continue }
                let b = copy.appendingPathComponent(other)
                if fm.contentsEqual(atPath: a.path, andPath: b.path) { note("untouched"); continue }
                guard let p = try? MovieShrinker.probe(a, tools: Movies.tools), let q = try? MovieShrinker.probe(b, tools: Movies.tools) else { note("unreadable"); continue }
                let labels = "\(p.width)x\(p.height) [\(p.colorSpace ?? "-")] → \(q.width)x\(q.height) [\(q.colorSpace ?? "-")]"
                guard let d = MovieShrinker.drawnDifference(source: a, encoded: b, probe: p, size: (q.width, q.height), tools: Movies.tools) else {
                    note("cannot tell", labels); continue
                }
                note(d.isSame ? "same" : "DIFFERENT", String(format: "cell %.2f tone %.2f  ", d.worstCell, d.toneShift) + labels)
            }
        }
        print("CAL total \(tally.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
    }

    private func size(_ url: URL) -> Int64 { SlimCoreTests.size(url) }
    private func treeSize(_ url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return SlimCoreTests.size(url) }
        var total: Int64 = 0
        for case let f as String in FileManager.default.enumerator(atPath: url.path)! { total += SlimCoreTests.size(url.appendingPathComponent(f)) }
        return total
    }
}
