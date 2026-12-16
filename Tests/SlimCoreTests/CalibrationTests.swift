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

    /// SLIM_WHY_ROOT=<unpacked deck: the folder that holds Index/> SLIM_WHY_DATA=<its Data folder> [SLIM_WHY_ONLY=<part of a name>,...] [SLIM_WHY_CRFS=21,18,15]:
    /// walk each movie through the steps of `MovieShrinker.shrink` and print which one decides (docs/findings.md, "Keynote layout").
    @Test func printWhyEachMovieOfARealDeckIsShrunkOrLeftAlone() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["SLIM_WHY_ROOT"], let dataPath = env["SLIM_WHY_DATA"] else { return }
        let layout = KeynoteLayout.read(indexRoot: URL(fileURLWithPath: root))
        let only = (env["SLIM_WHY_ONLY"] ?? "").split(separator: ",").map(String.init)
        // SLIM_WHY_CRFS=21,18,15: try these encoder settings instead of the level's own steps, and print each try.
        let crfs = env["SLIM_WHY_CRFS"].map { $0.split(separator: ",").compactMap { Int($0) } }
        let level = Level.balanced, tools = try Tools.locate()
        let work = TempDir("why")
        for name in try FileManager.default.contentsOfDirectory(atPath: dataPath).sorted() where only.isEmpty || only.contains(where: { name.contains($0) }) {
            let url = URL(fileURLWithPath: dataPath).appendingPathComponent(name)
            guard MediaSniffer.type(of: url) == .movie, let digest = KeynoteHandler.sha1(of: url) else { continue }
            func say(_ text: String) { print("CAL \(name.prefix(34).padding(toLength: 34, withPad: " ", startingAt: 0)) \(text)") }
            guard let p = try? MovieShrinker.probe(url, tools: tools) else { say("unreadable"); continue }
            let shown = layout?.neededPixels(name, digest: digest, longEdge: level.settings.keynoteLongEdge)
            let size = MovieShrinker.targetSize(p, level: level, shown: shown)
            let bpp = Double(p.bitRate) / (Double(p.width * p.height) * max(p.fps, 1))
            let head = "\(ByteFormat.string(self.size(url))) \(p.codec) \(p.width)x\(p.height) \(String(format: "%.0f fps %.1f s %.3f bits/pixel", p.fps, p.duration, bpp)), frame \(shown.map { "\(Int($0.width))x\(Int($0.height))" } ?? "unknown") → \(size.w)x\(size.h)"
            guard MovieShrinker.shouldAttempt(p, target: .keynote(container: "mp4"), level: level, shown: shown) else {
                say(head + ": not tried (\(p.madeBySlim ? "made by Slim" : p.hasAlpha ? "transparency" : p.interlaced ? "interlaced" : "already lean"))"); continue
            }
            var verdict = "quality check failed on every try"
            var steps = crfs ?? MovieShrinker.qualitySteps(level)
            let regular = steps.count
            var next = 0
            while next < steps.count {
                let crf = steps[next]
                next += 1
                let out = work.url.appendingPathComponent("\(UUID().uuidString).mp4")
                defer { try? FileManager.default.removeItem(at: out) }
                let run = try ProcessRunner.run(tools.ffmpeg, MovieShrinker.arguments(input: url, output: out, probe: p, target: .keynote(container: "mp4"), crf: crf, size: size))
                guard run.status == 0 else { verdict = "ffmpeg failed"; break }
                guard let s = try? MovieShrinker.score(encoded: out, source: url, size: size, tools: tools, isRGB: p.isRGB, isCancelled: { false }) else { verdict = "cannot score"; break }
                let ratio = Double(self.size(out)) / Double(max(1, self.size(url)))
                let scored = String(format: "crf %d: mean %.4f p5 %.4f, %.0f %% of the size", crf, s.mean, s.p5, ratio * 100)
                guard MovieShrinker.passes(s, level) else {
                    verdict = "quality check failed on every try [last: \(scored)]"
                    if crfs != nil { say("   " + scored) } else if next == regular, ratio <= MovieShrinker.roomForAFinerTry { steps.append(crf - 3) }
                    continue
                }
                let apart = MovieShrinker.drawnDifference(source: url, encoded: out, probe: p, size: size, tools: tools)
                let drawn = apart.map { String(format: "drawn cell %.2f tone %.2f", $0.worstCell, $0.toneShift) } ?? "drawn: cannot tell"
                if let apart, !apart.isSame { verdict = "drawn differently [\(scored), \(drawn)]"; break }
                verdict = (ratio <= 0.9 ? "SHRUNK" : "not 10 % smaller") + " [\(scored), \(drawn)]"
                break
            }
            say(head + ": " + verdict)
        }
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

    /// SLIM_PDF_EXPLAIN=<file> [SLIM_TRY_LEVEL=balanced] [SLIM_TRY_OUT=<folder>]: print, page by page, how the page
    /// check scores each copy the handler tries. With SLIM_TRY_OUT every tried copy is kept there to look at.
    @Test func explainThePageCheckOfAPDF() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SLIM_PDF_EXPLAIN"] else { return }
        let level = Level(rawValue: env["SLIM_TRY_LEVEL"] ?? "balanced") ?? .balanced
        let input = URL(fileURLWithPath: path), work = TempDir("explain")
        let out = work.url.appendingPathComponent("out.pdf")
        let context = HandlerContext(level: level, tools: try Tools.locate(), workFolder: work.sub("w"))
        let keep = env["SLIM_TRY_OUT"].map { URL(fileURLWithPath: $0) }
        let accept = env["SLIM_TRY_ACCEPT"] == "1"
        if let keep { try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true) }
        var pass = 0
        let t0 = Date()
        do {
            let report = try PDFHandler.shrink(input: input, output: out, context: context) { a, b, pages, level in
                pass += 1
                guard let da = CGPDFDocument(a as CFURL), let db = CGPDFDocument(b as CFURL) else { throw SlimError.damaged }
                print("CAL try \(pass): \(ByteFormat.string(self.size(a))) -> \(ByteFormat.string(self.size(b))), \(da.numberOfPages) pages, \(pages.count) looked at the \(level.rawValue) way")
                var failing: [Int] = []
                for n in pages {
                    guard let all = PDFCompare.scores(da, db, page: n, dpi: Double(level.settings.pageDPI)), let s = all.max(by: { $0.worst < $1.worst }) else { print("CAL   page \(n): cannot be drawn"); failing.append(n); continue }
                    let bad = !all.contains { PDFHandler.pagePasses($0, level) }
                    if accept {
                        // SLIM_TRY_ACCEPT=1: keep every picture and print how each page scores, drawn directly and larger.
                        if all[0].mean < 0.9995 || all[0].worst < 0.995 {
                            print("CAL   page \(n) " + all.map { String(format: "%.4f/%.4f", $0.mean, $0.worst) }.joined(separator: " | ") + (bad ? "  would fail" : ""))
                        }
                        continue
                    }
                    if bad { failing.append(n) }
                    if bad || pages.count <= 30 { print("CAL   page \(n) mean \(String(format: "%.4f", s.mean)) worst \(String(format: "%.4f", s.worst))\(bad ? "  FAILS" : "")") }
                }
                if let keep {
                    let copy = keep.appendingPathComponent(input.deletingPathExtension().lastPathComponent + "-try\(pass).pdf")
                    try? FileManager.default.removeItem(at: copy)
                    try? FileManager.default.copyItem(at: b, to: copy)
                }
                return failing
            }
            print("CAL result: \(report.alreadySmall ? "already small" : "copy of \(ByteFormat.string(self.size(out)))") in \(Int(Date().timeIntervalSince(t0))) s")
            for line in report.plainSummary() { print("CAL   " + line) }
        } catch { print("CAL result: \(error) in \(Int(Date().timeIntervalSince(t0))) s") }
    }

    /// SLIM_PDF_DETAIL=<file> [SLIM_TRY_LEVEL=smallest] [SLIM_DETAIL_OUT=<folder>]: for every picture that gets fewer
    /// pixels at the level, how much of its fine detail the smaller size keeps: against the picture as stored, and
    /// against the picture as the next gentler level would store it. With a folder, writes both sizes side by side.
    @Test func printHowMuchDetailEachPictureOfAPDFKeeps() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SLIM_PDF_DETAIL"] else { return }
        let level = Level(rawValue: env["SLIM_TRY_LEVEL"] ?? "smallest") ?? .smallest
        let gentler = Level.allCases[max(0, (Level.allCases.firstIndex(of: level) ?? 1) - 1)].settings
        let work = TempDir("detail")
        let out = env["SLIM_DETAIL_OUT"].map { URL(fileURLWithPath: $0) }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        let context = HandlerContext(level: level, tools: try Tools.locate(), workFolder: work.sub("w"))
        let (candidates, _) = try PDFHandler.remake(input: URL(fileURLWithPath: path), level: level, folder: work.sub("p"), context: context)
        for c in candidates where c.tw < c.w {
            guard let png = c.png, let data = try? Data(contentsOf: URL(fileURLWithPath: png)), let image = ImageCodec.decode(data),
                  let small = ImageShrinker.render(image, size: CGSize(width: c.tw, height: c.th), keepAlpha: false) else { continue }
            let k = Double(c.ppi) > Double(gentler.pdfDPIThreshold) ? Double(gentler.pdfDPITarget) / Double(c.ppi) : 1
            let gw = max(c.tw, Int((Double(c.w) * k).rounded())), gh = max(c.th, Int((Double(c.h) * k).rounded()))
            let mid = gw == c.w ? image : (ImageShrinker.render(image, size: CGSize(width: gw, height: gh), keepAlpha: false) ?? image)
            let a = QualityGuard.compare(image, small), b = QualityGuard.compare(mid, small)
            print(String(format: "CAL obj %d %dx%d %d ppi -> %dx%d (gentler %dx%d) page %d  vs stored %.3f/%.3f  vs gentler %.3f/%.3f",
                         c.obj, c.w, c.h, c.ppi, c.tw, c.th, gw, gh, c.pages?.first ?? 0, a.mean, a.worst, b.mean, b.worst))
            if let out, let up = ImageShrinker.render(small, size: CGSize(width: gw, height: gh), keepAlpha: false) {
                // The middle of both, at the gentler level's size: left as that level stores it, right what this level leaves.
                let w = min(gw, 640), h = min(gh, 420), box = CGRect(x: (gw - w) / 2, y: (gh - h) / 2, width: w, height: h)
                let sheet = CGContext(data: nil, width: w * 2 + 8, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                sheet.setFillColor(CGColor(red: 1, green: 0, blue: 1, alpha: 1)); sheet.fill(CGRect(x: 0, y: 0, width: w * 2 + 8, height: h))
                if let l = mid.cropping(to: box), let r = up.cropping(to: box) {
                    sheet.draw(l, in: CGRect(x: 0, y: 0, width: w, height: h)); sheet.draw(r, in: CGRect(x: w + 8, y: 0, width: w, height: h))
                    if let img = sheet.makeImage(), let bytes = ImageCodec.png(img) {
                        try? bytes.write(to: out.appendingPathComponent(String(format: "d%03d-w%03d-obj%d-p%d.png", Int(b.mean * 1000), Int(max(0, b.worst) * 1000), c.obj, c.pages?.first ?? 0)))
                    }
                }
            }
        }
    }

    /// SLIM_PDF_PAIR=<original>|<copy>: how each page of the copy scores against the original's at the distance every
    /// level looks from. Only pages that are not near-identical are printed.
    @Test func scoreTheCopyOfAPDFAtEveryLevelsDistance() throws {
        guard let pair = ProcessInfo.processInfo.environment["SLIM_PDF_PAIR"]?.split(separator: "|").map(String.init), pair.count == 2 else { return }
        guard let da = CGPDFDocument(URL(fileURLWithPath: pair[0]) as CFURL), let db = CGPDFDocument(URL(fileURLWithPath: pair[1]) as CFURL) else { throw SlimError.damaged }
        // SLIM_DISTANCES=150,110,75: other distances than the levels' own.
        let asked = ProcessInfo.processInfo.environment["SLIM_DISTANCES"]?.split(separator: ",").compactMap { Int($0) } ?? []
        let distances = asked.isEmpty ? Array(Set(Level.allCases.map(\.settings.pageDPI))).sorted(by: >) : asked
        var lowest = [Int: Similarity]()
        for n in 1...max(1, min(da.numberOfPages, db.numberOfPages)) {
            var cells: [String] = [], near = true
            for d in distances {
                guard let all = PDFCompare.scores(da, db, page: n, dpi: Double(d)), let s = all.max(by: { $0.worst < $1.worst }) else { cells.append("\(d): cannot be drawn"); near = false; continue }
                if s.mean < 0.9995 || s.worst < 0.995 { near = false }
                cells.append(String(format: "%d: %.3f/%.3f", d, s.mean, s.worst))
                let old = lowest[d] ?? Similarity(mean: 1, worst: 1)
                lowest[d] = Similarity(mean: min(old.mean, s.mean), worst: min(old.worst, s.worst))
            }
            if !near { print("CAL   page \(n)  " + cells.joined(separator: "   ")) }
        }
        print("CAL lowest  " + distances.map { String(format: "%d: %.3f/%.3f", $0, lowest[$0]?.mean ?? 1, lowest[$0]?.worst ?? 1) }.joined(separator: "   "))
    }

    /// SLIM_CALIBRATE_JPEGS=<folder>: what re-encoding each JPEG there at its own size saves under the quality guard.
    @Test func printSameSizeJPEGGain() throws {
        guard let dir = ProcessInfo.processInfo.environment["SLIM_CALIBRATE_JPEGS"] else { return }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { MediaSniffer.type(of: $0) == .jpeg }.sorted { size($0) > size($1) }
        var old: Int64 = 0, new: [Level: Int64] = [:], shown = 0
        for f in files {
            guard let img = ImageCodec.decode(try Data(contentsOf: f)), let model = img.colorSpace?.model, model == .rgb || model == .monochrome,
                  let ref = ImageShrinker.render(img, size: CGSize(width: img.width, height: img.height), keepAlpha: false) else { continue }
            let bytes = size(f)
            old += bytes
            var line = "\(f.lastPathComponent.prefix(18).padding(toLength: 18, withPad: " ", startingAt: 0)) \(img.width)x\(img.height) \(ByteFormat.string(bytes)) \(String(format: "%.2f", Double(bytes) * 8 / Double(img.width * img.height))) bits/px"
            for level in Level.allCases {
                let out = QualityGuard.guardedJPEG(ref, level: level).map { Int64($0.count) }
                let kept = out.map { Double($0) <= 0.9 * Double(bytes) ? $0 : bytes } ?? bytes
                new[level, default: 0] += kept
                line += " | \(level.rawValue.prefix(3)) \(out.map { ByteFormat.string($0) } ?? "guard says no")"
            }
            if shown < 12 { print("CAL " + line); shown += 1 }
        }
        print("CAL \(files.count) JPEGs, \(ByteFormat.string(old)) in all" + Level.allCases.map { " | \($0.rawValue) \(ByteFormat.string(new[$0] ?? old)) \(ByteFormat.percentSaved(old: old, new: new[$0] ?? old))" }.joined())
    }

    /// SLIM_PDF_PICTURES=<file> [SLIM_TRY_LEVEL=balanced]: print what the handler makes of each picture of a PDF,
    /// largest first, and for a picture it leaves alone what a JPEG and lossless rows would have weighed.
    @Test func explainEachPictureOfAPDF() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SLIM_PDF_PICTURES"] else { return }
        let level = Level(rawValue: env["SLIM_TRY_LEVEL"] ?? "balanced") ?? .balanced
        let work = TempDir("pictures")
        let context = HandlerContext(level: level, tools: try Tools.locate(), workFolder: work.sub("w"))
        let (candidates, changes) = try PDFHandler.remake(input: URL(fileURLWithPath: path), level: level, folder: work.sub("p"), context: context)
        let byObj = Dictionary(changes.map { ($0.picture.obj, $0) }, uniquingKeysWith: { a, _ in a })
        func kb(_ n: Int) -> String { ByteFormat.string(Int64(n)) }
        print("CAL \(candidates.count) pictures can be re-made, \(changes.count) get smaller")
        for c in candidates.sorted(by: { $0.bytes + ($0.maskBytes ?? 0) > $1.bytes + ($1.maskBytes ?? 0) }).prefix(40) {
            var line = "obj \(c.obj) \(c.w)x\(c.h) -> \(c.tw)x\(c.th) \(c.ppi) ppi \(c.filter) \(kb(c.bytes))"
            if let m = c.maskObj { line += " + mask \(m) \(c.mw ?? 0)x\(c.mh ?? 0) \(kb(c.maskBytes ?? 0))\(c.maskPlain == true ? "" : " (not plain)")" }
            if let change = byObj[c.obj] {
                line += "  =>  " + change.replacements.map { "\($0.kind) \($0.w)x\($0.h) \(kb(Int(size(URL(fileURLWithPath: $0.file)))))" }.joined(separator: " + ")
            } else if let png = c.png, let image = (try? Data(contentsOf: URL(fileURLWithPath: png))).flatMap(ImageCodec.decode) {
                let target = CGSize(width: c.tw, height: c.th)
                var reference: CGImage?
                var judge: ((CGImage, CGImage) -> Similarity)?
                if c.maskObj != nil {
                    let mask = c.maskPNG.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.flatMap(ImageCodec.decode)
                    let cut = mask.flatMap { Cutout.remake(colour: image, mask: $0, size: target) }
                    reference = cut?.colour
                    if let shows = cut?.mask { judge = { Cutout.likeness($0, $1, through: shows) } }
                } else {
                    reference = ImageShrinker.render(image, size: target, keepAlpha: false)
                }
                if let reference {
                    let jpeg = QualityGuard.guardedJPEG(reference, level: level, guardLevel: c.ppi < PDFHandler.magnifiedBelowPPI ? .gentle : level, judge: judge)
                    let rows = ImageCodec.png(reference).flatMap { PDFHandler.packedRows(ofPNG: $0, components: c.comps, width: reference.width, height: reference.height) }
                    line += "  =>  left: JPEG \(jpeg.map { kb($0.count) } ?? "guard says no"), lossless \(rows.map { kb($0.count) } ?? "none")"
                } else { line += "  =>  left: could not be re-made" }
            } else { line += "  =>  left: no pixels" }
            print("CAL   " + line)
        }
    }

    /// SLIM_PDF_SURVEY=<text file, one PDF path per line (text after a tab is ignored)>: for each PDF, where the
    /// bytes of its pictures sit: left alone by kind, and the candidates by storage and by resolution as shown.
    @Test func surveyThePicturesOfManyPDFs() throws {
        guard let list = ProcessInfo.processInfo.environment["SLIM_PDF_SURVEY"] else { return }
        let tools = try Tools.locate()
        func kb(_ n: Int) -> String { ByteFormat.string(Int64(n)) }
        for (n, line) in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n").enumerated() {
            let path = String(line.split(separator: "\t", omittingEmptySubsequences: false)[0])
            let work = TempDir("survey")
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            guard let all = try? PDFHandler.inventory(URL(fileURLWithPath: path), tools: tools, workFolder: work.url) else { print("CAL file \(n + 1) \(kb(size)): cannot be read"); continue }
            var groups: [String: (n: Int, bytes: Int, bits: Double, pixels: Double)] = [:]
            for p in all {
                let key: String
                if let skip = p.skip { key = "left alone (\(skip))" } else {
                    let band = p.ppi < 110 ? "under 110" : p.ppi < 150 ? "110-149" : p.ppi < 225 ? "150-224" : p.ppi < 300 ? "225-299" : "300 up"
                    key = "\(p.filter == "/DCTDecode" ? "JPEG" : "lossless")\(p.maskObj != nil ? " see-through" : "") \(band) ppi"
                }
                var g = groups[key] ?? (0, 0, 0, 0)
                g.n += 1; g.bytes += p.bytes + (p.maskBytes ?? 0); g.bits += Double(p.bytes) * 8; g.pixels += Double(p.w * p.h)
                groups[key] = g
            }
            let pictureBytes = groups.values.reduce(0) { $0 + $1.bytes }
            print("CAL file \(n + 1) \(kb(size)): \(all.count) pictures hold \(kb(pictureBytes))")
            for (key, g) in groups.sorted(by: { $0.value.bytes > $1.value.bytes }) where g.bytes * 50 >= max(1, size) {
                print(String(format: "CAL     %@: %d, %@, %.1f bits per pixel", key, g.n, kb(g.bytes), g.bits / max(1, g.pixels)))
            }
        }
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
