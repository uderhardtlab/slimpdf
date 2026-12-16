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
    /// The pages (from 1) that show the picture.
    public let pages: [Int]?
    /// A see-through picture keeps what shows of it in a second picture, its mask. nil for an ordinary picture.
    public let maskObj: Int?
    /// Stored pixels and bytes of the mask.
    public let mw: Int?, mh: Int?
    public let maskBytes: Int?
    /// True when the mask can be re-made along with the picture: plain 8-bit grey, the picture's own size,
    /// and used by no other picture.
    public let maskPlain: Bool?
    public let maskPNG: String?
}

/// Shrinks one PDF. Only pictures are re-made. Text, fonts, links and page content are not rebuilt.
public enum PDFHandler {
    /// Returns those of `pages` (counted from 1) that do not look the same in the original and in the copy,
    /// judged the way `level` judges a page.
    typealias PageCheck = (_ original: URL, _ copy: URL, _ pages: [Int], _ level: Level) throws -> [Int]

    static let markerKey = "SlimLevel"
    /// Pictures stored below this resolution are shown magnified, and so are compression marks.
    static let magnifiedBelowPPI = 110
    /// A JPEG that keeps its pixels is saved again only when it holds enough bits per pixel (a level setting;
    /// 2.5 is the same line as for pictures in decks), and only for a quarter fewer bytes.
    static let sameSizeJPEGGain = 0.75
    /// Every page that shows a changed picture is checked, up to this many. Beyond it they are spread evenly.
    static let maxCheckedPicturePages = 120

    /// The level noted in a file Slim made earlier. nil for every other PDF.
    public static func marker(of url: URL) -> Level? {
        guard let doc = CGPDFDocument(url as CFURL), let info = doc.info else { return nil }
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(info, markerKey, &value), let value, let text = CGPDFStringCopyTextString(value) else { return nil }
        return Level(rawValue: text as String)
    }

    public static func shrink(input: URL, output: URL, context: HandlerContext) throws -> Report {
        try shrink(input: input, output: output, context: context) { a, b, pages, level in
            try PDFCompare.failingPages(a, b, pages: pages, dpi: Double(level.settings.pageDPI), isCancelled: context.isCancelled) { pagePasses($0, level) }
        }
    }

    static func shrink(input: URL, output: URL, context: HandlerContext, check: PageCheck) throws -> Report {
        try context.checkCancelled()
        guard let doc = CGPDFDocument(input as CFURL) else { throw SlimError.damaged }
        if doc.isEncrypted { throw SlimError.passwordProtected }
        guard doc.numberOfPages > 0 else { throw SlimError.damaged }
        if isSigned(input) { throw SlimError.signedPDF }
        // A copy Slim made is never shrunk again: every pass would cost a little more quality.
        if marker(of: input) != nil { return Report(alreadySmall: true) }

        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: output) } }
        let level = context.level
        let folder = context.workFolder.appendingPathComponent("pdf-\(level.rawValue)")
        let (candidates, changes) = try remake(input: input, level: level, folder: folder, context: context)

        // A page that no longer looks the same gets its pictures as the next gentler level makes them, and is then
        // judged the way that level judges. After the gentlest level it gets its own pictures back. The rest of the
        // copy stays as it is. So a stronger level never ends up with more of the original than a gentler one.
        var active = changes
        var givenBack: Set<Int> = []
        var madeAt: [Int: Level] = [:]          // pictures that stepped down, and the level they are at now
        var judgedAt: [Int: Level] = [:]        // pages that stepped down, and the level that judges them now
        var ownAgain: Set<Int> = []             // pages that have nothing gentler left to try
        var pages = pagesToCheck(active, of: doc.numberOfPages)
        let checked = Set(pages)
        var round = 0
        while true {
            try context.checkCancelled()
            context.progress(.stage("Saving"))
            let applied = try apply(active.flatMap(\.replacements), input: input, output: output, level: level, folder: folder, context: context)
            guard pagesMatch(input, output) else { throw SlimError.checkFailed("the pages changed") }
            context.progress(.stage("Checking"))
            var failing: Set<Int> = []
            for judge in Level.allCases {
                let group = pages.filter { (judgedAt[$0] ?? level) == judge }
                if !group.isEmpty { failing.formUnion(try check(input, output, group, judge)) }
            }
            try context.checkCancelled()
            if failing.isEmpty {
                keep = true
                return report(candidates, active, applied, givenBack)
            }
            let blamed = active.filter { !failing.isDisjoint(with: $0.picture.pages ?? []) }
            // With its own pictures a page must look as before. If it does not, something else went wrong.
            guard !blamed.isEmpty else { throw SlimError.checkFailed("a page looks different") }
            // Every failing page steps one level gentler. A picture follows the page that needs it gentlest.
            var wanted: [Int: Level?] = [:]
            for page in failing.sorted() {
                let next = ownAgain.contains(page) ? nil : (judgedAt[page] ?? level).gentler
                if let next { judgedAt[page] = next } else { ownAgain.insert(page); judgedAt[page] = Level.allCases[0] }
                for change in blamed where change.picture.pages?.contains(page) == true {
                    let obj = change.picture.obj
                    switch (wanted[obj], next) {
                    case (.none, _): wanted[obj] = .some(next)
                    case (.some(.some(let had)), .some(let next)) where isGentler(next, than: had): wanted[obj] = .some(next)
                    case (.some(.some), .none): wanted[obj] = .some(nil)
                    default: break
                    }
                }
            }
            var steps: [Level: Set<Int>] = [:]
            var changed: Set<Int> = []
            for (obj, to) in wanted {
                guard let to else { givenBack.insert(obj); changed.insert(obj); continue }
                if isGentler(to, than: madeAt[obj] ?? level) { steps[to, default: []].insert(obj); changed.insert(obj) }
            }
            // Every page that shows a picture that now changes is looked at again, not only the pages that failed.
            let shown = Set(active.filter { changed.contains($0.picture.obj) }.flatMap { $0.picture.pages ?? [] })
            for gentler in Level.allCases {
                guard let objs = steps[gentler] else { continue }
                round += 1
                let again = context.workFolder.appendingPathComponent("pdf-\(gentler.rawValue)-\(round)")
                let made = try remake(input: input, level: gentler, folder: again, context: context, only: objs).changes
                let byObj = Dictionary(made.map { ($0.picture.obj, $0) }, uniquingKeysWith: { a, _ in a })
                for obj in objs.sorted() {
                    active.removeAll { $0.picture.obj == obj }
                    // What the gentler level leaves alone is back as it was.
                    if let change = byObj[obj] { active.append(change); madeAt[obj] = gentler } else { givenBack.insert(obj) }
                }
            }
            active.removeAll { givenBack.contains($0.picture.obj) }
            pages = failing.union(shown.intersection(checked)).sorted()
        }
    }

    private static func isGentler(_ a: Level, than b: Level) -> Bool {
        (Level.allCases.firstIndex(of: a) ?? 0) < (Level.allCases.firstIndex(of: b) ?? 0)
    }

    /// The pages to compare: those showing a changed picture, plus a spread over the whole file that would
    /// notice damage to anything else.
    static func pagesToCheck(_ changes: [Change], of count: Int) -> [Int] {
        var shown = Array(Set(changes.flatMap { $0.picture.pages ?? [] })).filter { $0 >= 1 && $0 <= count }.sorted()
        if shown.count > maxCheckedPicturePages {
            shown = PDFCompare.sampledPages(of: shown.count, limit: maxCheckedPicturePages).map { shown[$0 - 1] }
        }
        return Array(Set(shown).union(PDFCompare.sampledPages(of: count))).sorted()
    }

    private static func report(_ candidates: [PDFPicture], _ active: [Change], _ applied: [Int: Applied], _ givenBack: Set<Int>) -> Report {
        var report = Report()
        let changed = Dictionary(active.map { ($0.picture.obj, $0) }, uniquingKeysWith: { a, _ in a })
        for c in candidates {
            let name = "Picture \(c.obj)"
            // A see-through picture counts together with its mask.
            let parts = (changed[c.obj]?.replacements ?? []).compactMap { applied[$0.obj] }.filter(\.replaced)
            if !parts.isEmpty, applied[c.obj]?.replaced == true {
                let untouchedMask = parts.count == 1 ? Int64(c.maskBytes ?? 0) : 0
                report.items.append(ItemReport(name: name, kind: .picture, oldBytes: Int64(parts.reduce(0) { $0 + $1.old }) + untouchedMask,
                                               newBytes: Int64(parts.reduce(0) { $0 + $1.new }) + untouchedMask, action: .shrunk))
            } else {
                let bytes = Int64(c.bytes + (c.maskBytes ?? 0))
                report.items.append(ItemReport(name: name, kind: .picture, oldBytes: bytes, newBytes: bytes,
                                               action: .kept(reason: givenBack.contains(c.obj) ? "page check" : "no safe gain")))
            }
        }
        return report
    }

    /// The whole-page safety net. The fine check is done per picture, so this one only has to catch a page
    /// that came out visibly different.
    static func pagePasses(_ s: Similarity, _ level: Level) -> Bool {
        s.mean >= level.settings.pageMean && s.worst >= level.settings.pageWorst
    }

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

    // MARK: Pictures

    struct Replacement: Encodable, Sendable {
        let obj: Int; let file: String; let kind: String; let w: Int; let h: Int; let comps: Int
        /// Set for a mask: the picture that must have been stored anew first. A smaller mask over a picture that
        /// kept its pixels would show what the old mask hid.
        var after: Int? = nil
    }
    /// What is stored anew for one picture: the picture itself and, for a see-through one, perhaps its mask.
    struct Change: Sendable { let picture: PDFPicture; let replacements: [Replacement] }
    struct Applied: Decodable { let obj: Int; let old: Int; let new: Int; let replaced: Bool }

    /// Reads the pictures out and re-makes each one that can become smaller. Nothing is written to a PDF yet.
    /// With `only`, just the pictures with those object numbers are re-made.
    static func remake(input: URL, level: Level, folder: URL, context: HandlerContext, only: Set<Int>? = nil) throws -> (candidates: [PDFPicture], changes: [Change]) {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = level.settings

        context.progress(.stage("Reading"))
        let pictures = try extract(input, tools: context.tools, folder: folder, threshold: Double(settings.pdfDPIThreshold),
                                   target: Double(settings.pdfDPITarget), mode: "write", heavy: settings.sameSizeJPEGBitsPerPixel, only: only, isCancelled: context.isCancelled)
        let candidates = pictures.filter { $0.skip == nil && $0.png != nil && (only?.contains($0.obj) ?? true) }

        context.progress(.stage("Pictures"))
        if !candidates.isEmpty { context.progress(.item(done: 0, total: candidates.count, label: "picture")) }
        let chosen = Locked<[Int: Change]>([:])
        let done = Locked<Int>(0)
        DispatchQueue.concurrentPerform(iterations: candidates.count) { i in
            if context.isCancelled() { return }
            if let r = encode(candidates[i], level: level, folder: folder) { chosen.update { $0[i] = Change(picture: candidates[i], replacements: r) } }
            let n = done.update { $0 += 1; return $0 }
            context.progress(.item(done: n, total: candidates.count, label: "picture"))
        }
        try context.checkCancelled()
        return (candidates, candidates.indices.compactMap { chosen.value[$0] })
    }

    /// Writes the copy with the given pictures swapped in. Says, per object, what was stored.
    static func apply(_ replacements: [Replacement], input: URL, output: URL, level: Level, folder: URL, context: HandlerContext) throws -> [Int: Applied] {
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        let script = folder.appendingPathComponent("apply.js"), list = folder.appendingPathComponent("replacements.json")
        try Data(PDFScripts.apply.utf8).write(to: script)
        try JSONEncoder().encode(replacements).write(to: list)
        let run = try ProcessRunner.run(context.tools.mutool, ["run", script.path, input.path, output.path, list.path, level.rawValue],
                                        isCancelled: context.isCancelled)
        guard run.status == 0, fm.fileExists(atPath: output.path), let applied: [Applied] = lastJSON(run.stdout) else {
            throw SlimError.toolFailed(String(run.stderr.suffix(300)))
        }
        return Dictionary(applied.map { ($0.obj, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private static func extract(_ url: URL, tools: Tools, folder: URL, threshold: Double, target: Double, mode: String,
                                heavy: Double = Level.balanced.settings.sameSizeJPEGBitsPerPixel, only: Set<Int>? = nil,
                                isCancelled: @Sendable () -> Bool) throws -> [PDFPicture] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("extract.js")
        try Data(PDFScripts.extract.utf8).write(to: script)
        let wanted = only.map { $0.sorted().map(String.init).joined(separator: ",") } ?? ""
        let run = try ProcessRunner.run(tools.mutool, ["run", script.path, url.path, folder.path, String(threshold), String(target), mode, String(heavy), wanted],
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
    private static func encode(_ rec: PDFPicture, level: Level, folder: URL) -> [Replacement]? {
        guard let path = rec.png, let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = ImageCodec.decode(data),
              image.width == rec.w, image.height == rec.h, let space = image.colorSpace, space.supportsOutput else { return nil }
        // The numbers are put back under the PDF's own colour space, so they must stay in the space they came in.
        guard [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo),
              (space.model == .rgb && rec.comps == 3) || (space.model == .monochrome && rec.comps == 1) else { return nil }
        let downscaled = rec.tw != rec.w || rec.th != rec.h
        let target = CGSize(width: rec.tw, height: rec.th)
        let reference: CGImage
        var newMask: CGImage?
        var judge: ((CGImage, CGImage) -> Similarity)?
        if rec.maskObj != nil {
            // See-through: what the mask hides must not leak into what shows (see Cutout).
            guard let maskPath = rec.maskPNG, let maskData = try? Data(contentsOf: URL(fileURLWithPath: maskPath)), let mask = ImageCodec.decode(maskData),
                  let cut = Cutout.remake(colour: image, mask: mask, size: target) else { return nil }
            reference = cut.colour
            if downscaled, rec.maskPlain == true { newMask = cut.mask }
            // A JPEG of it is judged by what shows, not by what the mask hides.
            let shows = cut.mask
            judge = { Cutout.likeness($0, $1, through: shows) }
        } else {
            guard let plain = downscaled ? ImageShrinker.render(image, size: target, keepAlpha: false) : image else { return nil }
            reference = plain
        }
        let guardLevel: Level = rec.ppi < magnifiedBelowPPI ? .gentle : level
        let limit = 0.9 * Double(rec.bytes)
        let jpeg = QualityGuard.guardedJPEG(reference, level: level, guardLevel: guardLevel, judge: judge)
        func store(_ d: Data, _ kind: String) -> [Replacement]? {
            let url = folder.appendingPathComponent("new-\(rec.obj).\(kind)")
            guard (try? d.write(to: url)) != nil else { return nil }
            var out = [Replacement(obj: rec.obj, file: url.path, kind: kind, w: reference.width, h: reference.height, comps: rec.comps)]
            // The mask follows the picture to its new size, stored without loss.
            if let newMask, let maskObj = rec.maskObj,
               let rows = ImageCodec.png(newMask).flatMap({ packedRows(ofPNG: $0, components: 1, width: newMask.width, height: newMask.height) }) {
                let maskURL = folder.appendingPathComponent("new-mask-\(maskObj).flate")
                if (try? rows.write(to: maskURL)) != nil {
                    out.append(Replacement(obj: maskObj, file: maskURL.path, kind: "flate", w: newMask.width, h: newMask.height, comps: 1, after: rec.obj))
                }
            }
            return out
        }
        if rec.filter == "/DCTDecode" {
            // With its pixels kept, a JPEG is saved again only for a clear gain: every new save costs a little.
            guard let j = jpeg, Double(j.count) <= (downscaled ? limit : sameSizeJPEGGain * Double(rec.bytes)) else { return nil }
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
