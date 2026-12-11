import CoreGraphics
import Foundation

/// One picture object of a PDF, as `PDFScripts.extract` reports it.
public struct PDFPicture: Decodable, Sendable, Equatable {
    public let obj: Int
    /// Stored pixels.
    public let w: Int, h: Int
    /// Pixels it should have at the level's resolution.
    public let tw: Int, th: Int
    /// Stored pixels per inch where the picture is shown largest.
    public let ppi: Int
    public let filter: String
    public let comps: Int
    /// Size of the stored stream.
    public let bytes: Int
    /// Why the picture is not a candidate, if it is not.
    public let skip: String?
    public let png: String?
}

/// Shrinks one PDF. Only pictures are re-made. Text, fonts, links and page content are not rebuilt.
public enum PDFHandler {
    typealias Comparer = (URL, URL) throws -> Similarity

    static let markerKey = "SlimLevel"
    /// Pictures stored below this resolution are shown magnified, and so are compression marks.
    static let magnifiedBelowPPI = 110

    /// The level noted in a file Slim made earlier. nil for every other PDF.
    public static func marker(of url: URL) -> Level? {
        guard let doc = CGPDFDocument(url as CFURL), let info = doc.info else { return nil }
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(info, markerKey, &value), let value, let text = CGPDFStringCopyTextString(value) else { return nil }
        return Level(rawValue: text as String)
    }

    public static func shrink(input: URL, output: URL, context: HandlerContext) throws -> Report {
        try shrink(input: input, output: output, context: context, compare: PDFCompare.compare)
    }

    static func shrink(input: URL, output: URL, context: HandlerContext, compare: Comparer) throws -> Report {
        try context.checkCancelled()
        guard let doc = CGPDFDocument(input as CFURL) else { throw SlimError.damaged }
        if doc.isEncrypted { throw SlimError.passwordProtected }
        guard doc.numberOfPages > 0 else { throw SlimError.damaged }
        if isSigned(input) { throw SlimError.signedPDF }
        // A copy Slim made is never shrunk again: every pass would cost a little more quality.
        if marker(of: input) != nil { return Report(alreadySmall: true) }

        let fm = FileManager.default
        var level = context.level
        while true {
            try context.checkCancelled()
            var keep = false
            defer { if !keep { try? fm.removeItem(at: output) } }
            let report = try build(input: input, output: output, level: level, context: context)
            guard pagesMatch(input, output) else { throw SlimError.checkFailed("the pages changed") }
            if pagePasses(try compare(input, output), level) {
                keep = true
                return report
            }
            // The pages no longer look the same: once more, one step gentler, then give up.
            guard level == context.level, let gentler = level.gentler else { throw SlimError.qualityNotMet }
            level = gentler
        }
    }

    /// The whole-page safety net. The fine check is done per picture, so this one only has to catch a page
    /// that came out visibly different.
    static func pagePasses(_ s: Similarity, _ level: Level) -> Bool {
        s.mean >= pageMean && s.worst >= pageWorst
    }
    static let pageMean = 0.96
    static let pageWorst = 0.80

    /// Every picture object that some page shows, with its stored size. Nothing is written.
    static func inventory(_ url: URL, tools: Tools, workFolder: URL) throws -> [PDFPicture] {
        try extract(url, tools: tools, folder: workFolder, threshold: 1e9, target: 1e9, mode: "list", isCancelled: { false })
    }

    /// True when both files have the same pages: count, sizes, crop and rotation.
    static func pagesMatch(_ a: URL, _ b: URL) -> Bool {
        guard let da = CGPDFDocument(a as CFURL), let db = CGPDFDocument(b as CFURL), da.numberOfPages == db.numberOfPages else { return false }
        func same(_ x: CGRect, _ y: CGRect) -> Bool {
            abs(x.minX - y.minX) < 0.01 && abs(x.minY - y.minY) < 0.01 && abs(x.width - y.width) < 0.01 && abs(x.height - y.height) < 0.01
        }
        for n in stride(from: 1, through: da.numberOfPages, by: 1) {
            guard let pa = da.page(at: n), let pb = db.page(at: n), pa.rotationAngle == pb.rotationAngle,
                  same(pa.getBoxRect(.mediaBox), pb.getBoxRect(.mediaBox)), same(pa.getBoxRect(.cropBox), pb.getBoxRect(.cropBox)) else { return false }
        }
        return true
    }

    /// A signed PDF names the byte ranges its signature covers. That entry is never inside compressed data.
    static func isSigned(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return data.range(of: Data("/ByteRange".utf8)) != nil
    }

    // MARK: One pass

    private struct Replacement: Encodable { let obj: Int; let file: String; let kind: String; let w: Int; let h: Int; let comps: Int }
    private struct Applied: Decodable { let obj: Int; let old: Int; let new: Int; let replaced: Bool }

    private static func build(input: URL, output: URL, level: Level, context: HandlerContext) throws -> Report {
        let fm = FileManager.default
        let folder = context.workFolder.appendingPathComponent("pdf-\(level.rawValue)")
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = level.settings

        context.progress(.stage("Reading"))
        let pictures = try extract(input, tools: context.tools, folder: folder, threshold: Double(settings.pdfDPIThreshold),
                                   target: Double(settings.pdfDPITarget), mode: "write", isCancelled: context.isCancelled)
        let candidates = pictures.filter { $0.skip == nil && $0.png != nil }

        context.progress(.stage("Pictures"))
        if !candidates.isEmpty { context.progress(.item(done: 0, total: candidates.count, label: "picture")) }
        let chosen = Locked<[Int: Replacement]>([:])
        let done = Locked<Int>(0)
        DispatchQueue.concurrentPerform(iterations: candidates.count) { i in
            if context.isCancelled() { return }
            if let r = encode(candidates[i], level: level, folder: folder) { chosen.update { $0[i] = r } }
            let n = done.update { $0 += 1; return $0 }
            context.progress(.item(done: n, total: candidates.count, label: "picture"))
        }
        try context.checkCancelled()

        context.progress(.stage("Saving"))
        let script = folder.appendingPathComponent("apply.js"), list = folder.appendingPathComponent("replacements.json")
        try Data(PDFScripts.apply.utf8).write(to: script)
        try JSONEncoder().encode(candidates.indices.compactMap { chosen.value[$0] }).write(to: list)
        let run = try ProcessRunner.run(context.tools.mutool, ["run", script.path, input.path, output.path, list.path, level.rawValue],
                                        isCancelled: context.isCancelled)
        guard run.status == 0, fm.fileExists(atPath: output.path), let applied: [Applied] = lastJSON(run.stdout) else {
            throw SlimError.toolFailed(String(run.stderr.suffix(300)))
        }

        var report = Report()
        let byObject = Dictionary(applied.map { ($0.obj, $0) }, uniquingKeysWith: { a, _ in a })
        for c in candidates {
            let name = "Picture \(c.obj)"
            if let a = byObject[c.obj], a.replaced {
                report.items.append(ItemReport(name: name, kind: .picture, oldBytes: Int64(a.old), newBytes: Int64(a.new), action: .shrunk))
            } else {
                report.items.append(ItemReport(name: name, kind: .picture, oldBytes: Int64(c.bytes), newBytes: Int64(c.bytes), action: .kept(reason: "no safe gain")))
            }
        }
        return report
    }

    private static func extract(_ url: URL, tools: Tools, folder: URL, threshold: Double, target: Double, mode: String,
                                isCancelled: @Sendable () -> Bool) throws -> [PDFPicture] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("extract.js")
        try Data(PDFScripts.extract.utf8).write(to: script)
        let run = try ProcessRunner.run(tools.mutool, ["run", script.path, url.path, folder.path, String(threshold), String(target), mode],
                                        isCancelled: isCancelled)
        guard run.status == 0, let pictures: [PDFPicture] = lastJSON(run.stdout) else {
            throw SlimError.toolFailed(String(run.stderr.suffix(300)))
        }
        return pictures
    }

    /// The scripts print one line of JSON last. Anything the engine prints before it is ignored.
    private static func lastJSON<T: Decodable>(_ stdout: Data) -> T? {
        let text = String(decoding: stdout, as: UTF8.self)
        guard let line = text.split(separator: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(line.utf8))
    }

    /// Re-makes one picture under the same rules as for decks. Returns what to store, or nil to leave it.
    private static func encode(_ rec: PDFPicture, level: Level, folder: URL) -> Replacement? {
        guard let path = rec.png, let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = ImageCodec.decode(data),
              image.width == rec.w, image.height == rec.h, let space = image.colorSpace, space.supportsOutput else { return nil }
        // The numbers are put back under the PDF's own colour space, so they must stay in the space they came in.
        guard [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo),
              (space.model == .rgb && rec.comps == 3) || (space.model == .monochrome && rec.comps == 1) else { return nil }
        let downscaled = rec.tw != rec.w || rec.th != rec.h
        guard let reference = downscaled ? ImageShrinker.render(image, size: CGSize(width: rec.tw, height: rec.th), keepAlpha: false) : image else { return nil }
        let guardLevel: Level = rec.ppi < magnifiedBelowPPI ? .gentle : level
        let limit = 0.9 * Double(rec.bytes)
        let jpeg = QualityGuard.guardedJPEG(reference, level: level, guardLevel: guardLevel)
        func store(_ d: Data, _ kind: String) -> Replacement? {
            let url = folder.appendingPathComponent("new-\(rec.obj).\(kind)")
            guard (try? d.write(to: url)) != nil else { return nil }
            return Replacement(obj: rec.obj, file: url.path, kind: kind, w: reference.width, h: reference.height, comps: rec.comps)
        }
        if rec.filter == "/DCTDecode" {
            guard downscaled, let j = jpeg, Double(j.count) <= limit else { return nil }
            return store(j, "jpeg")
        }
        let rows = ImageCodec.png(reference).flatMap { packedRows(ofPNG: $0, components: rec.comps, width: reference.width, height: reference.height) }
        if let j = jpeg, Double(j.count) <= limit, rows.map({ Double(j.count) <= 0.7 * Double($0.count) }) ?? true { return store(j, "jpeg") }
        // Flat graphics and screenshots stay lossless: fewer pixels only.
        if downscaled, let r = rows, Double(r.count) <= limit { return store(r, "flate") }
        return nil
    }

    /// The compressed pixel rows of a plain PNG (8 bits, grey or RGB, not interlaced). A PDF can store exactly
    /// these bytes as a Flate stream with PNG prediction, so nothing has to be compressed a second time.
    static func packedRows(ofPNG png: Data, components: Int, width: Int, height: Int) -> Data? {
        let b = [UInt8](png)
        guard b.count > 33, Array(b[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] else { return nil }
        func be32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        var out = Data()
        var p = 8, sawHeader = false
        while p + 12 <= b.count {
            let length = be32(p)
            guard length >= 0, p + 12 + length <= b.count else { return nil }
            let type = String(bytes: b[(p + 4)..<(p + 8)], encoding: .ascii) ?? ""
            let body = (p + 8)..<(p + 8 + length)
            switch type {
            case "IHDR":
                guard length == 13 else { return nil }
                let q = body.lowerBound
                // width, height, depth 8, colour type 0 (grey) or 2 (RGB), deflate, adaptive filters, not interlaced
                guard be32(q) == width, be32(q + 4) == height, b[q + 8] == 8, b[q + 9] == (components == 1 ? 0 : 2),
                      b[q + 10] == 0, b[q + 11] == 0, b[q + 12] == 0 else { return nil }
                sawHeader = true
            case "PLTE", "tRNS": return nil
            case "IDAT": out.append(contentsOf: b[body])
            case "IEND": return sawHeader && !out.isEmpty ? out : nil
            default: break
            }
            p += 12 + length
        }
        return nil
    }
}
