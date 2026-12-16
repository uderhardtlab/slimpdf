import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import SlimCore

enum PDFs {
    struct Placement { let image: CGImage; let rect: CGRect }
    /// Small pages keep the page comparison quick in unoptimised test builds.
    struct Page { var text: String; var pictures: [Placement] = []; var box = CGRect(x: 0, y: 0, width: 360, height: 300) }

    /// Changes a PDF in place with a piece of MuPDF JavaScript. The script finds the file open as `doc`, and `S(v)`
    /// to print a value. For kinds of PDF that Apple's own writer never makes.
    @discardableResult static func edit(_ url: URL, _ script: String) throws -> URL {
        let folder = url.deletingLastPathComponent(), js = folder.appendingPathComponent("edit-\(UUID().uuidString).js")
        let out = folder.appendingPathComponent("edited-\(UUID().uuidString).pdf")
        let whole = """
        var doc = Document.openDocument(scriptArgs[0]);
        function S(v) { return (v === null || v === undefined) ? "null" : String(v); }
        function eachPicture(f) {
          for (var i = 1, n = doc.countObjects(); i < n; i++) {
            var o = doc.newIndirect(i, 0);
            if (o.isStream() && S(o.get("Subtype")) == "/Image" && S(o.get("ImageMask")) != "true") f(o, i);
          }
        }
        \(script)
        doc.save(scriptArgs[1], "compress=yes");
        """
        try whole.write(to: js, atomically: true, encoding: .utf8)
        let run = try ProcessRunner.run(Movies.tools.mutool, ["run", js.path, url.path, out.path])
        guard run.status == 0, FileManager.default.fileExists(atPath: out.path) else { throw SlimError.checkFailed("the test PDF could not be edited: \(run.stderr)") }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: out, to: url)
        try? FileManager.default.removeItem(at: js)
        return url
    }

    /// Turns every soft mask into a hard one: a 1-bit stencil under /Mask, as older PDF writers store cut-outs.
    static let hardMasks = """
    eachPicture(function (o) {
      if (S(o.get("SMask")) == "null") return;
      var pix = doc.loadImage(o).getMask().toPixmap(), w = pix.getWidth(), h = pix.getHeight(), buf = new Buffer();
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x += 8) {
          var b = 0;
          for (var k = 0; k < 8; k++) b = (b << 1) | ((x + k >= w || pix.getSample(x + k, y, 0) < 128) ? 1 : 0);   // 1 hides
          buf.writeByte(b);
        }
      }
      var d = doc.newDictionary();
      d.put("Type", doc.newName("XObject")); d.put("Subtype", doc.newName("Image"));
      d.put("Width", w); d.put("Height", h); d.put("ImageMask", true); d.put("BitsPerComponent", 1);
      o.delete("SMask"); o.put("Mask", doc.addStream(buf, d));
    });
    """

    /// A real PDF made by CoreGraphics: one line of text per page plus pictures.
    @discardableResult
    static func make(_ url: URL, _ pages: [Page], password: String? = nil) -> URL {
        var first = pages[0].box
        var options: [CFString: Any] = [:]
        if let password { options[kCGPDFContextUserPassword] = password; options[kCGPDFContextOwnerPassword] = password }
        let ctx = CGContext(url as CFURL, mediaBox: &first, options as CFDictionary)!
        for page in pages {
            var box = page.box
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            ctx.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            for p in page.pictures { ctx.draw(p.image, in: p.rect) }
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: page.text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            ctx.textPosition = CGPoint(x: 20, y: page.box.height - 24)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    static func text(_ url: URL) -> [String] {
        guard let doc = PDFDocument(url: url) else { return [] }
        return (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
    }

    static func boxes(_ url: URL) -> [CGRect] {
        guard let doc = CGPDFDocument(url as CFURL) else { return [] }
        return (1...max(1, doc.numberOfPages)).compactMap { doc.page(at: $0)?.getBoxRect(.mediaBox) }
    }

    /// The fixture most tests share: a big photo shown small, a flat drawing, a small photo shown twice, and a text page.
    static func pictureHeavy(_ url: URL) -> URL {
        let photo = Pictures.image(.photo, 1200, 900), twice = Pictures.image(.photo, 600, 450)
        return make(url, [
            Page(text: "Überblick: Zellen im Gewebe, Seite 1", pictures: [
                Placement(image: photo, rect: CGRect(x: 20, y: 60, width: 144, height: 108)),               // 600 per inch
                Placement(image: twice, rect: CGRect(x: 200, y: 100, width: 18, height: 13.5)),             // 2400 per inch here
            ]),
            Page(text: "Second page, wide", pictures: [
                Placement(image: twice, rect: CGRect(x: 20, y: 20, width: 216, height: 162)),               // 200 per inch here
            ], box: CGRect(x: 0, y: 0, width: 400, height: 240)),
            Page(text: "Only words on this page."),
        ])
    }
}

/// Shrunk once at Balanced and shared by the tests that only look at the result.
final class ShrunkPDF: @unchecked Sendable {
    static let shared = ShrunkPDF()
    let t = TempDir("pdf")
    let input: URL, output: URL
    let report: Report
    let before: Data
    init() {
        input = PDFs.pictureHeavy(t.url.appendingPathComponent("Vortrag über Zellen.pdf"))
        before = try! Data(contentsOf: input)
        output = t.url.appendingPathComponent("out.pdf")
        report = try! PDFHandler.shrink(input: input, output: output, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("work")))
    }
}

@Suite struct PDFHandlerTests {
    let d = ShrunkPDF.shared

    @Test func testPictureHeavyPDFShrinks() {
        #expect(size(d.output) < size(d.input) / 3)
        #expect(d.report.items.filter { $0.action == .shrunk }.count == 2)
        #expect(d.report.saved(.picture) > 0 && d.report.alreadySmall == false)
    }

    @Test func testPicturesAreSizedForTheirLargestUse() throws {
        let after = try PDFHandler.inventory(d.output, tools: Movies.tools, workFolder: d.t.sub("inv")).sorted { $0.w > $1.w }
        #expect(after.count == 2)
        // The picture shown at 200 per inch on page 2 keeps its pixels, although page 1 shows it tiny.
        #expect(after[0].w == 600 && after[0].h == 450)
        // 600 per inch is above the 300 limit: down to 200 per inch.
        #expect(after[1].w == 400 && after[1].h == 300)
        #expect(after.allSatisfy { $0.filter == "/DCTDecode" })
    }

    @Test func testPageCountAndSizesEqual() {
        #expect(PDFs.boxes(d.output) == PDFs.boxes(d.input))
        #expect(PDFs.boxes(d.output).count == 3)
        #expect(PDFHandler.pagesMatch(d.input, d.output))
    }

    @Test func testTextIdentical() {
        #expect(PDFs.text(d.output) == PDFs.text(d.input))
        #expect(PDFs.text(d.output)[0].contains("Überblick"))
    }

    @Test func testPagesStillLookTheSame() throws {
        let s = try PDFCompare.compare(d.input, d.output)
        #expect(s.mean > 0.97 && s.worst > 0.9)
    }

    @Test func testMarkerWrittenAndRead() {
        #expect(PDFHandler.marker(of: d.input) == nil)
        #expect(PDFHandler.marker(of: d.output) == .balanced)
    }

    @Test func testSecondRunIsAlreadySmall() throws {
        let again = d.t.url.appendingPathComponent("again.pdf")
        let report = try PDFHandler.shrink(input: d.output, output: again, context: HandlerContext(level: .strong, tools: Movies.tools, workFolder: d.t.sub("work2")))
        #expect(report.alreadySmall && report.items.isEmpty)
        #expect(!exists(again))
    }

    @Test func testOriginalIsNotChanged() throws {
        #expect(try Data(contentsOf: d.input) == d.before)
    }

    @Test func testLockedPDFThrowsPasswordProtected() {
        let t = TempDir()
        let locked = PDFs.make(t.url.appendingPathComponent("locked.pdf"), [PDFs.Page(text: "secret")], password: "pw")
        let out = t.url.appendingPathComponent("o.pdf")
        #expect(throws: SlimError.passwordProtected) { try PDFHandler.shrink(input: locked, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"))) }
        #expect(!exists(out))
    }

    @Test func testSignedPDFThrowsSigned() throws {
        let t = TempDir()
        let plain = PDFs.make(t.url.appendingPathComponent("plain.pdf"), [PDFs.Page(text: "contract")])
        // What a signing tool appends: a signature dictionary that names the byte ranges it covers.
        var bytes = try Data(contentsOf: plain)
        bytes.append(Data("\n90 0 obj\n<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 100 200 300] /Contents <00> >>\nendobj\n".utf8))
        let signed = t.file("signed.pdf", bytes), out = t.url.appendingPathComponent("o.pdf")
        #expect(throws: SlimError.signedPDF) { try PDFHandler.shrink(input: signed, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"))) }
        #expect(!exists(out))
    }

    // A page that fails the look-alike check costs only its own pictures, never the whole copy.
    /// Two pages, each with a photo of 400 pixels per inch, four inches wide.
    private func twoPhotoPages(_ t: TempDir) -> URL {
        func page(_ n: Int) -> PDFs.Page {
            PDFs.Page(text: "Page \(n)", pictures: [PDFs.Placement(image: Pictures.image(.photo, 1600 + n, 1200), rect: CGRect(x: 20, y: 20, width: 288, height: 216))])
        }
        return PDFs.make(t.url.appendingPathComponent("in.pdf"), [page(0), page(1)])
    }

    // A page that does not pass is not thrown back to its original at once. Its pictures are made again one level
    // gentler, and the page is then judged the way that level judges. The rest of the copy stays as it is.
    @Test func testAFailingPageGetsItsPicturesOneLevelGentlerAndTheRestStaysSmall() throws {
        let t = TempDir()
        let input = twoPhotoPages(t), out = t.url.appendingPathComponent("o.pdf")
        let asked = Locked<[String]>([])
        let pageTwoFailsAtSmallest: PDFHandler.PageCheck = { _, _, pages, level in
            asked.update { $0.append("\(pages) \(level.rawValue)") }
            return level == .smallest && pages.contains(2) ? [2] : []
        }
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .smallest, tools: Movies.tools, workFolder: t.sub("w")), check: pageTwoFailsAtSmallest)
        // First both pages at the chosen level, then only the page that failed, one level gentler.
        #expect(asked.value == ["[1, 2] smallest", "[2] strong"])
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv")).sorted { $0.w < $1.w }
        // Page 1 holds its picture at 110 per inch, page 2 at Strong's 150 per inch. Both are still JPEGs.
        #expect(after.map(\.w) == [440, 600] && after.allSatisfy { $0.filter == "/DCTDecode" })
        #expect(report.items.filter { $0.action == .shrunk }.count == 2)
        #expect(!report.items.contains { $0.action == .kept(reason: "page check") })
        #expect(PDFHandler.marker(of: out) == .smallest)
    }

    // After the gentlest level the page gets its own pictures back. With those it must pass.
    @Test func testAPageThatFailsAtEveryLevelGetsItsOwnPicturesBack() throws {
        let t = TempDir()
        let input = twoPhotoPages(t), out = t.url.appendingPathComponent("o.pdf")
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0")).sorted { $0.w < $1.w }
        let asked = Locked<[String]>([])
        let pageTwoOnlyPassesAsItWas: PDFHandler.PageCheck = { _, copy, pages, level in
            asked.update { $0.append("\(pages) \(level.rawValue)") }
            let now = try PDFHandler.inventory(copy, tools: Movies.tools, workFolder: t.sub("inv-\(asked.value.count)"))
            let asItWas = now.contains { $0.w == 1601 && $0.filter == before[1].filter && $0.bytes == before[1].bytes }
            return pages.contains(2) && !asItWas ? [2] : []
        }
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .strong, tools: Movies.tools, workFolder: t.sub("w")), check: pageTwoOnlyPassesAsItWas)
        // Strong, then Balanced, then Gentle (which keeps all 1601 pixels, as a JPEG), then the picture as it was,
        // judged from as close as the gentlest level looks.
        #expect(asked.value == ["[1, 2] strong", "[2] balanced", "[2] gentle", "[2] gentle"])
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv")).sorted { $0.w < $1.w }
        #expect(after.map(\.w) == [600, 1601])
        #expect(after[1].filter == before[1].filter && after[1].bytes == before[1].bytes)
        #expect(report.items.filter { $0.action == .shrunk }.count == 1)
        #expect(report.items.filter { $0.action == .kept(reason: "page check") }.count == 1)
        #expect(PDFHandler.marker(of: out) == .strong)
        #expect(size(out) < size(input))
    }

    /// Two pages that show one and the same photo, 400 pixels per inch, four inches wide.
    private func twoPagesOnePhoto(_ t: TempDir) throws -> URL {
        let shared = Pictures.image(.photo, 1600, 1200)
        func page(_ n: Int) -> PDFs.Page { PDFs.Page(text: "Page \(n)", pictures: [PDFs.Placement(image: shared, rect: CGRect(x: 20, y: 20, width: 288, height: 216))]) }
        let input = PDFs.make(t.url.appendingPathComponent("in.pdf"), [page(1), page(2)])
        try #require(try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0")).count == 1)
        return input
    }

    // A picture that several pages show follows the page that needs it gentlest. Every page that shows it is
    // looked at again with the picture it ends up with, each the way its own level judges.
    @Test func testAPictureOnTwoPagesFollowsThePageThatNeedsItGentler() throws {
        let t = TempDir()
        let input = try twoPagesOnePhoto(t), out = t.url.appendingPathComponent("o.pdf")
        let asked = Locked<[String]>([])
        let pageTwoFailsBelowBalanced: PDFHandler.PageCheck = { _, _, pages, level in
            asked.update { $0.append("\(pages) \(level.rawValue)") }
            return pages.contains(2) && (level == .smallest || level == .strong) ? [2] : []
        }
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .smallest, tools: Movies.tools, workFolder: t.sub("w")), check: pageTwoFailsBelowBalanced)
        #expect(asked.value == ["[1, 2] smallest", "[2] strong", "[1] smallest", "[2] balanced", "[1] smallest"])
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.map(\.w) == [800])          // Balanced: 200 per inch
    }

    // Two pages can ask for different levels in the same round. The picture takes the gentler of the two.
    @Test func testWhenTwoPagesNeedDifferentLevelsThePictureTakesTheGentler() throws {
        let t = TempDir()
        let input = try twoPagesOnePhoto(t), out = t.url.appendingPathComponent("o.pdf")
        let asked = Locked<[String]>([])
        // Page 2 fails at Smallest and at Strong. Page 1 passes at first and fails at Smallest when it is looked at again.
        let check: PDFHandler.PageCheck = { _, _, pages, level in
            asked.update { $0.append("\(pages) \(level.rawValue)") }
            var failing: [Int] = []
            if pages.contains(1) && level == .smallest && asked.value.count > 1 { failing.append(1) }
            if pages.contains(2) && (level == .smallest || level == .strong) { failing.append(2) }
            return failing
        }
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .smallest, tools: Movies.tools, workFolder: t.sub("w")), check: check)
        // Round 2: page 1 asks for Strong, page 2 for Balanced. Round 3 looks at both with the Balanced picture.
        #expect(asked.value == ["[1, 2] smallest", "[2] strong", "[1] smallest", "[2] balanced", "[1] strong"])
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.map(\.w) == [800])
    }

    // A gentler round is for a few pictures. It must not read every picture of the file out again.
    @Test func testAGentlerRoundReadsOutOnlyThePicturesItNeeds() throws {
        let t = TempDir()
        let input = twoPhotoPages(t)
        let one = try #require(try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0")).first).obj
        let folder = t.url.appendingPathComponent("again")
        let made = try PDFHandler.remake(input: input, level: .strong, folder: folder, context: HandlerContext(level: .smallest, tools: Movies.tools, workFolder: t.sub("w")), only: [one])
        #expect(made.changes.map(\.picture.obj) == [one])
        let readOut = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }
        #expect(readOut == ["img-\(one).png"])
    }

    // Version 1.3 judged the pages of every level from as close as Balanced. A stronger copy then got its sharper
    // pictures back, page by page, and came out larger than a gentler one. Now each level looks from its own
    // distance, and a page that still does not pass steps one level gentler instead of back to the original.
    @Test func testAStrongerLevelNeverGivesALargerCopy() throws {
        let t = TempDir()
        // Slides that were saved as pictures, 400 per inch: one with lettering, one a photo, one with lettering
        // too fine for the lowest level.
        func page(_ image: CGImage) -> PDFs.Page {
            PDFs.Page(text: "Slide", pictures: [PDFs.Placement(image: image, rect: CGRect(x: 20, y: 20, width: 288, height: 216))])
        }
        let input = PDFs.make(t.url.appendingPathComponent("slides.pdf"), [
            page(Pictures.lettering(1600, 1200, grain: true, stroke: 4)),
            page(Pictures.image(.photo, 1600, 1200)),
            page(Pictures.lettering(1600, 1200, grain: true, stroke: 2)),
        ])
        var sizes: [Int64] = [], widths: [[Int]] = []
        for level in Level.allCases {
            let out = t.url.appendingPathComponent("\(level.rawValue).pdf")
            let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: level, tools: Movies.tools, workFolder: t.sub("w-\(level.rawValue)")))
            // No page had to take its own pictures back.
            #expect(!report.items.contains { $0.action == .kept(reason: "page check") }, "\(level)")
            sizes.append(size(out))
            widths.append(try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("i-\(level.rawValue)")).map(\.w).sorted())
        }
        // 400 per inch stays at Gentle, then 200, 150 and 110 per inch on a picture four inches wide. Seen from as
        // close as Balanced looks, the lettering at 110 per inch would not pass: Smallest keeps it because it looks
        // from further away. The finest lettering does not pass there either and keeps the picture Strong makes.
        #expect(widths == [[1600, 1600, 1600], [800, 800, 800], [600, 600, 600], [440, 440, 600]])
        #expect(sizes == sizes.sorted(by: >) && Set(sizes).count == 4, "\(sizes)")
    }

    @Test func testSmallestMarksItsCopyAndLeavesItAloneAfterwards() throws {
        let t = TempDir()
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("in.pdf")), out = t.url.appendingPathComponent("o.pdf")
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .smallest, tools: Movies.tools, workFolder: t.sub("w")))
        #expect(report.items.contains { $0.action == .shrunk })
        #expect(PDFHandler.marker(of: out) == .smallest)
        #expect(size(out) < size(ShrunkPDF.shared.output), "smaller than the Balanced copy of the same file")
        let again = try PDFHandler.shrink(input: out, output: t.url.appendingPathComponent("o2.pdf"), context: HandlerContext(level: .smallest, tools: Movies.tools, workFolder: t.sub("w2")))
        #expect(again.alreadySmall)
        // Text and page count are what they were.
        #expect(PDFs.text(out) == PDFs.text(input))
    }

    // A talk exported from PowerPoint holds JPEGs at about one bit per pixel. Only Smallest takes those on.
    @Test func testOnlySmallestSavesATightlyPackedJPEGAgain() throws {
        let t = TempDir()
        // Shown at 150 per inch: no level drops pixels here. Stored at about 1.5 bits per pixel.
        let packed = try #require(ImageCodec.jpeg(Pictures.image(.photo, 600, 450), quality: 0.9, fullChroma: false))
        let bitsPerPixel = Double(packed.count) * 8 / (600 * 450)
        try #require(bitsPerPixel > 1.0 && bitsPerPixel < 2.5, "\(bitsPerPixel)")
        let input = PDFs.make(t.url.appendingPathComponent("talk.pdf"), [PDFs.Page(text: "Photo", pictures: [
            PDFs.Placement(image: try #require(ImageCodec.decode(packed)), rect: CGRect(x: 20, y: 20, width: 288, height: 216))])])
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        try #require(before.count == 1 && before[0].filter == "/DCTDecode" && before[0].w == 600)
        func after(_ level: Level) throws -> PDFPicture {
            let out = t.url.appendingPathComponent("\(level.rawValue).pdf")
            _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: level, tools: Movies.tools, workFolder: t.sub("w-\(level.rawValue)")))
            return try #require(try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("i-\(level.rawValue)")).first)
        }
        #expect(try after(.strong).bytes == before[0].bytes)
        let small = try after(.smallest)
        #expect(small.w == 600 && small.h == 450 && small.filter == "/DCTDecode")
        #expect(small.bytes < before[0].bytes * 3 / 4)
    }

    @Test func testAPageThatStaysDifferentWithItsOwnPicturesIsAnError() {
        let t = TempDir()
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("in.pdf")), out = t.url.appendingPathComponent("o.pdf")
        let alwaysPageThree: PDFHandler.PageCheck = { _, _, _, _ in [3] }      // page 3 has no picture at all
        #expect(throws: SlimError.checkFailed("a page looks different")) {
            try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")), check: alwaysPageThree)
        }
        #expect(!exists(out))
    }

    @Test func testEveryPageWithAChangedPictureIsChecked() throws {
        let t = TempDir()
        // 30 pages. Pictures only on pages 13 and 16, which the even spread of 12 pages misses.
        #expect(!PDFCompare.sampledPages(of: 30).contains(13) && !PDFCompare.sampledPages(of: 30).contains(16))
        let photo = Pictures.image(.photo, 900, 675)
        var pages = (1...30).map { PDFs.Page(text: "Page \($0)") }
        for n in [13, 16] { pages[n - 1].pictures = [PDFs.Placement(image: photo, rect: CGRect(x: 20, y: 60, width: 108, height: 81))] }
        let input = PDFs.make(t.url.appendingPathComponent("long.pdf"), pages), out = t.url.appendingPathComponent("o.pdf")
        let asked = Locked<[Int]>([])
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"))) { _, _, pages, _ in
            asked.update { $0 = pages }
            return []
        }
        #expect(asked.value.contains(13) && asked.value.contains(16) && asked.value.contains(1) && asked.value.contains(30))
        #expect(asked.value == asked.value.sorted() && Set(asked.value).count == asked.value.count)
    }

    @Test func testNoMoreThan120PicturePagesAreCheckedPlusTheSpread() throws {
        func change(_ pages: [Int]) throws -> PDFHandler.Change {
            let json = #"{"obj":7,"w":10,"h":10,"tw":5,"th":5,"ppi":600,"filter":"/FlateDecode","comps":3,"bytes":100,"pages":\#(pages)}"#
            return PDFHandler.Change(picture: try JSONDecoder().decode(PDFPicture.self, from: Data(json.utf8)), replacements: [])
        }
        let all = PDFHandler.pagesToCheck([try change(Array(1...500))], of: 500)
        #expect(all.count <= PDFHandler.maxCheckedPicturePages + PDFCompare.maxPages && all.count >= PDFHandler.maxCheckedPicturePages)
        #expect(all.first == 1 && all.last == 500 && all == all.sorted() && Set(all).count == all.count)
        // Page numbers a broken file might claim are ignored.
        #expect(PDFHandler.pagesToCheck([try change([0, 3, 99])], of: 5) == [1, 2, 3, 4, 5])
    }

    // The fault behind "could not be made smaller": a see-through picture got dark rims when it was made smaller.
    @Test func testSeeThroughPictureKeepsCleanEdges() throws {
        let t = TempDir()
        // Pale discs on a see-through ground. Where nothing shows, the file stores black.
        let art = Pictures.make(1800, 1350, alpha: true) { x, y in
            let dx = Double(x % 300) - 150, dy = Double(y % 300) - 150
            return dx * dx + dy * dy < 110 * 110 ? (250, 240, 170, 255) : (0, 0, 0, 0)
        }
        let place = CGRect(x: 40, y: 60, width: 216, height: 162)                // 600 per inch
        let input = PDFs.make(t.url.appendingPathComponent("art.pdf"), [PDFs.Page(text: "Figure", pictures: [PDFs.Placement(image: art, rect: place)])])
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        #expect(before.count == 1 && before[0].maskObj != nil)                   // stored as a picture plus a mask
        let out = t.url.appendingPathComponent("o.pdf")
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        #expect(report.items.contains { $0.action == .shrunk })
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.count == 1 && after[0].w == 600 && after[0].h == 450)      // 200 per inch
        // The mask went down with the picture.
        #expect(after[0].mw == 600 && after[0].mh == 450)
        // On the white page nothing may be darker than the pale discs.
        let darkestBefore = try darkest(input, in: place), darkestAfter = try darkest(out, in: place)
        #expect(darkestBefore > 200)
        #expect(darkestAfter >= darkestBefore - 12)
        let s = try PDFCompare.compare(input, out)
        #expect(s.mean > 0.98 && s.worst > 0.9)
    }

    /// The darkest green value Apple's renderer draws inside `rect` (in page units, origin bottom left) on page 1.
    private func darkest(_ url: URL, in rect: CGRect) throws -> Int {
        let doc = try #require(CGPDFDocument(url as CFURL)), page = try #require(doc.page(at: 1))
        let image = try #require(PDFCompare.render(page))
        let box = page.getBoxRect(.cropBox), k = Double(image.width) / Double(box.width)
        let px = Pictures.bytes(of: image)
        var low = 255
        let x0 = Int(Double(rect.minX) * k) + 2, x1 = Int(Double(rect.maxX) * k) - 2
        let y0 = Int(Double(box.height - rect.maxY) * k) + 2, y1 = Int(Double(box.height - rect.minY) * k) - 2
        for y in y0..<y1 { for x in x0..<x1 { low = min(low, Int(px[(y * image.width + x) * 4 + 1])) } }
        return low
    }

    @Test func testSeeThroughPictureThatOnlyBecomesAJPEGKeepsItsMask() throws {
        let t = TempDir()
        // A photo with a soft round edge, shown at 200 per inch: no fewer pixels at Balanced, but JPEG instead of lossless.
        let base = Pictures.image(.photo, 600, 450)
        let photo = Pictures.bytes(of: base)
        let cut = Pictures.make(600, 450, alpha: true) { x, y in
            let d = ((Double(x) - 300) * (Double(x) - 300) + (Double(y) - 225) * (Double(y) - 225)).squareRoot()
            let a = UInt8(max(0, min(255, (200 - d) * 12)))
            let i = (y * 600 + x) * 4
            return (photo[i], photo[i + 1], photo[i + 2], a)
        }
        let input = PDFs.make(t.url.appendingPathComponent("cut.pdf"), [PDFs.Page(text: "Cut-out", pictures: [
            PDFs.Placement(image: cut, rect: CGRect(x: 40, y: 60, width: 216, height: 162))])])
        let out = t.url.appendingPathComponent("o.pdf")
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.count == 1 && after[0].w == 600 && after[0].filter == "/DCTDecode")
        #expect(after[0].mw == 600 && after[0].maskBytes == before[0].maskBytes)     // the mask is untouched
        let s = try PDFCompare.compare(input, out)
        #expect(s.mean > 0.98 && s.worst > 0.9)
    }

    /// Pale discs on a see-through ground, 900x675 shown at 600 per inch. Where nothing shows, the file stores black.
    private func discs(_ t: TempDir, _ name: String) -> (url: URL, place: CGRect) {
        let art = Pictures.make(900, 675, alpha: true) { x, y in
            let dx = Double(x % 150) - 75, dy = Double(y % 150) - 75
            return dx * dx + dy * dy < 55 * 55 ? (250, 240, 170, 255) : (0, 0, 0, 0)
        }
        let place = CGRect(x: 40, y: 60, width: 108, height: 81)
        return (PDFs.make(t.url.appendingPathComponent(name), [PDFs.Page(text: "Figure", pictures: [PDFs.Placement(image: art, rect: place)])]), place)
    }

    // Older writers cut a picture out with a 1-bit stencil instead of a soft mask. Same fault, same cure; the stencil stays.
    @Test func testPictureBehindAHardMaskGetsSmallerWithCleanEdges() throws {
        let t = TempDir()
        let (input, place) = discs(t, "hard.pdf")
        try PDFs.edit(input, PDFs.hardMasks)
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        #expect(before.count == 1 && before[0].skip == nil && before[0].maskObj != nil && before[0].maskPlain == false)
        let out = t.url.appendingPathComponent("o.pdf")
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        #expect(report.items.contains { $0.action == .shrunk })
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.count == 1 && after[0].w == 300 && after[0].h == 225)                       // 200 per inch
        #expect(after[0].mw == 900 && after[0].mh == 675 && after[0].maskBytes == before[0].maskBytes)   // the stencil is untouched
        let darkestBefore = try darkest(input, in: place), darkestAfter = try darkest(out, in: place)
        #expect(darkestBefore > 200)
        #expect(darkestAfter >= darkestBefore - 12)
        let s = try PDFCompare.compare(input, out)
        #expect(s.mean > 0.98 && s.worst > 0.9)
    }

    // A page may draw the mask itself, as a grey picture. Then it is not only a mask, and must keep its pixels.
    @Test func testAMaskThatAPageAlsoDrawsIsLeftAsItIs() throws {
        let t = TempDir()
        let (input, _) = discs(t, "drawn.pdf")
        try PDFs.edit(input, """
        eachPicture(function (o) {
          var m = o.get("SMask");
          if (S(m) == "null") return;
          var page = doc.findPage(0), res = page.get("Resources"), xo = res.get("XObject");
          xo.put("MaskDrawn", m);
          var buf = new Buffer(); buf.write("q 144 0 0 108 180 150 cm /MaskDrawn Do Q\\n");
          var extra = doc.addStream(buf, doc.newDictionary()), old = page.get("Contents"), all = doc.newArray();
          if (old.isArray()) { for (var i = 0; i < old.length; i++) all.push(old.get(i)); } else all.push(old);
          all.push(extra);
          page.put("Contents", all);
        });
        """)
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        let picture = try #require(before.first { $0.maskObj != nil }), maskObj = try #require(picture.maskObj)
        #expect(picture.skip == nil && picture.maskPlain == false)
        // Drawn at 450 per inch, the mask would be a candidate of its own if it were an ordinary picture.
        let asPicture = try #require(before.first { $0.obj == maskObj })
        #expect(asPicture.skip == "mask" && asPicture.ppi > 300)
        let out = t.url.appendingPathComponent("o.pdf")
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        let small = try #require(after.first { $0.maskObj != nil })
        #expect(small.w == 300 && small.mw == 900 && small.mh == 675)
    }

    // A /Mask entry must name a 1-bit stencil. Anything else there is not understood, so the picture is left alone.
    @Test func testPictureWithAnOddMaskEntryIsLeftAlone() throws {
        let t = TempDir()
        let (input, _) = discs(t, "odd.pdf")
        try PDFs.edit(input, """
        eachPicture(function (o) {
          var m = o.get("SMask");
          if (S(m) == "null") return;
          o.delete("SMask"); o.put("Mask", m);
        });
        """)
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        #expect(before.count == 1 && before[0].skip == "mask")
    }

    // A mask that reads its numbers the other way round is rare. Such a picture is left alone rather than guessed at.
    @Test func testPictureWhoseMaskHasItsOwnDecodeIsLeftAlone() throws {
        let t = TempDir()
        let (input, _) = discs(t, "decode.pdf")
        try PDFs.edit(input, """
        eachPicture(function (o) {
          var m = o.get("SMask");
          if (S(m) == "null") return;
          var a = doc.newArray(); a.push(1); a.push(0); m.put("Decode", a);
        });
        """)
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        #expect(before.count == 1 && before[0].skip == "mask-decode")
        let out = t.url.appendingPathComponent("o.pdf")
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        #expect(!report.items.contains { $0.action == .shrunk })
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.count == 1 && after[0].w == 900 && after[0].mw == 900)
    }

    // A smaller mask over a picture that kept its size would show what the old mask hid.
    @Test func testAMaskIsOnlyStoredAnewTogetherWithItsPicture() throws {
        let t = TempDir()
        let (input, _) = discs(t, "pair.pdf")
        let rec = try #require(try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0")).first)
        let maskObj = try #require(rec.maskObj)
        let folder = t.sub("files")
        func rows(_ image: CGImage, _ comps: Int, _ name: String) throws -> String {
            let data = try #require(ImageCodec.png(image).flatMap { PDFHandler.packedRows(ofPNG: $0, components: comps, width: image.width, height: image.height) })
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            return url.path
        }
        let smallMask = try rows(Pictures.plane(300, 225) { x, _ in x < 150 ? 255 : 0 }, 1, "mask.flate")
        let smallPicture = try rows(Pictures.make(300, 225) { _, _ in (250, 240, 170, 255) }, 3, "picture.flate")
        let empty = folder.appendingPathComponent("empty.flate")
        try Data().write(to: empty)
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"))
        func apply(_ picture: String, _ name: String) throws -> [Int: PDFHandler.Applied] {
            try PDFHandler.apply([
                PDFHandler.Replacement(obj: rec.obj, file: picture, kind: "flate", w: 300, h: 225, comps: 3),
                PDFHandler.Replacement(obj: maskObj, file: smallMask, kind: "flate", w: 300, h: 225, comps: 1, after: rec.obj),
            ], input: input, output: t.url.appendingPathComponent(name), level: .balanced, folder: t.sub("a-" + name), context: context)
        }
        let failed = try apply(empty.path, "failed.pdf")
        #expect(failed[rec.obj]?.replaced == false && failed[maskObj]?.replaced == false)
        let kept = try PDFHandler.inventory(t.url.appendingPathComponent("failed.pdf"), tools: Movies.tools, workFolder: t.sub("inv1"))
        #expect(kept.first?.w == 900 && kept.first?.mw == 900)
        let worked = try apply(smallPicture, "worked.pdf")
        #expect(worked[rec.obj]?.replaced == true && worked[maskObj]?.replaced == true)
    }

    @Test func testHeavyJPEGIsSavedAgainAtItsOwnSize() throws {
        let t = TempDir()
        // A JPEG saved at top quality, shown at 200 per inch: too few pixels to drop any, but far more bytes than it needs.
        let heavy = try #require(ImageCodec.jpeg(Pictures.image(.photo, 800, 600), quality: 1.0, fullChroma: true))
        let image = try #require(ImageCodec.decode(heavy))
        let input = PDFs.make(t.url.appendingPathComponent("heavy.pdf"), [PDFs.Page(text: "Photo", pictures: [
            PDFs.Placement(image: image, rect: CGRect(x: 20, y: 20, width: 288, height: 216))])])
        let before = try PDFHandler.inventory(input, tools: Movies.tools, workFolder: t.sub("inv0"))
        try #require(before.count == 1 && before[0].filter == "/DCTDecode")
        let out = t.url.appendingPathComponent("o.pdf")
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.count == 1 && after[0].w == 800 && after[0].h == 600 && after[0].filter == "/DCTDecode")
        #expect(after[0].bytes < before[0].bytes * 7 / 10)
        let s = try PDFCompare.compare(input, out)
        #expect(s.mean > 0.98 && s.worst > 0.9)
    }

    // Review Focus 2
    @Test func testTextOnlyPDFComesThroughWhole() throws {
        let t = TempDir()
        let input = PDFs.make(t.url.appendingPathComponent("words.pdf"), [PDFs.Page(text: "Nothing to shrink here"), PDFs.Page(text: "Nor here")])
        let out = t.url.appendingPathComponent("o.pdf")
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .strong, tools: Movies.tools, workFolder: t.sub("w")))
        #expect(report.items.isEmpty && !report.alreadySmall)
        #expect(PDFs.text(out) == PDFs.text(input))
    }

    // Review Focus 3
    @Test func testBrokenFileThrowsDamaged() {
        let t = TempDir()
        let junk = t.file("junk.pdf", Array("%PDF-1.4 but then nothing that makes sense at all".utf8)), out = t.url.appendingPathComponent("o.pdf")
        #expect(throws: SlimError.damaged) { try PDFHandler.shrink(input: junk, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"))) }
        #expect(!exists(out))
    }

    @Test func testCancelThrowsCancelled() {
        let t = TempDir()
        let out = t.url.appendingPathComponent("o.pdf")
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"), isCancelled: { true })
        #expect(throws: SlimError.cancelled) { try PDFHandler.shrink(input: d.input, output: out, context: context) }
        #expect(!exists(out))
    }

    @Test func testPackedRowsOfAPNG() throws {
        let rgb = try #require(ImageCodec.png(Pictures.image(.flat, 40, 30)))
        let rows = try #require(PDFHandler.packedRows(ofPNG: rgb, components: 3, width: 40, height: 30))
        #expect(rows.count > 10 && rows.count < rgb.count)
        #expect(rows.first == 0x78 || rows.first == 0x68 || rows.first == 0x58 || rows.first == 0x48 || rows.first == 0x38 || rows.first == 0x28 || rows.first == 0x18 || rows.first == 0x08)   // a zlib stream
        // Wrong size, wrong channel count, an alpha channel, or not a PNG at all: no rows.
        #expect(PDFHandler.packedRows(ofPNG: rgb, components: 3, width: 41, height: 30) == nil)
        #expect(PDFHandler.packedRows(ofPNG: rgb, components: 1, width: 40, height: 30) == nil)
        let alpha = try #require(ImageCodec.png(Pictures.make(40, 30, alpha: true) { x, _ in (10, 20, 30, UInt8(x * 6)) }))
        #expect(PDFHandler.packedRows(ofPNG: alpha, components: 3, width: 40, height: 30) == nil)
        #expect(PDFHandler.packedRows(ofPNG: Data([1, 2, 3]), components: 3, width: 40, height: 30) == nil)
        #expect(PDFHandler.packedRows(ofPNG: rgb.prefix(rgb.count - 20), components: 3, width: 40, height: 30) == nil)
        let grey = try #require(ImageCodec.png(Pictures.grey(40, 30)))
        #expect(PDFHandler.packedRows(ofPNG: grey, components: 1, width: 40, height: 30) != nil)
    }

    @Test func testFlatDrawingStaysLossless() throws {
        let t = TempDir()
        // Sharp flat colour, stored far above the limit: fewer pixels, but no JPEG marks.
        let chart = Pictures.make(2400, 1800) { x, y in
            if x < 1200 && y < 900 { return (30, 60, 200, 255) }
            return (x / 300 + y / 300) % 2 == 0 ? (255, 255, 255, 255) : (220, 40, 40, 255)
        }
        let input = PDFs.make(t.url.appendingPathComponent("flat.pdf"), [PDFs.Page(text: "Chart", pictures: [
            PDFs.Placement(image: chart, rect: CGRect(x: 40, y: 100, width: 144, height: 108))])])
        let out = t.url.appendingPathComponent("o.pdf")
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")))
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv"))
        #expect(after.count == 1 && after[0].filter == "/FlateDecode")
        #expect(after[0].w == 400 && after[0].h == 300)
        // The picture must still decode to the same look: blue top-left quarter, red and white squares elsewhere.
        let s = try PDFCompare.compare(input, out)
        #expect(s.mean > 0.99 && s.worst > 0.95)
    }
}

@Suite struct PDFCompareTests {
    let t = TempDir("cmp")

    @Test func testAFileMatchesItself() throws {
        let a = PDFs.pictureHeavy(t.url.appendingPathComponent("a.pdf"))
        let s = try PDFCompare.compare(a, a)
        #expect(s.mean > 0.9999 && s.worst > 0.9999)
    }

    @Test func testADifferentPictureScoresLow() throws {
        func doc(_ name: String, _ p: Pattern) -> URL {
            PDFs.make(t.url.appendingPathComponent(name), [PDFs.Page(text: "Same words", pictures: [
                PDFs.Placement(image: Pictures.image(p, 600, 450), rect: CGRect(x: 20, y: 20, width: 320, height: 240))])])
        }
        let s = try PDFCompare.compare(doc("a.pdf", .photo), doc("b.pdf", .flat))
        #expect(s.worst < 0.5)
    }

    // Apple's renderer draws a JPEG and a lossless picture of the same pixels differently when it draws them small.
    // The check must not take that for damage.
    @Test func testSamePixelsStoredAsJPEGStillMatch() throws {
        // Bright threads and grain on black, detail down to single pixels, like a microscope picture.
        let fine = Pictures.make(900, 900) { x, y in
            var hash = UInt32(truncatingIfNeeded: x &* 73856093 ^ y &* 19349663)
            hash ^= hash >> 13; hash = hash &* 0x5bd1e995; hash ^= hash >> 15
            let thread = (x + 2 * y) % 23 < 2 || (3 * x - y + 4000) % 31 < 2
            let v = UInt8(min(255, (thread ? 190 : 15) + Int(hash % 60)))
            return (v, v, v, 255)
        }
        let jpeg = try #require(ImageCodec.jpeg(fine, quality: 1.0, fullChroma: true)), asJPEG = try #require(ImageCodec.decode(jpeg))
        func doc(_ name: String, _ image: CGImage) -> URL {
            PDFs.make(t.url.appendingPathComponent(name), [PDFs.Page(text: "Same words", pictures: [
                PDFs.Placement(image: image, rect: CGRect(x: 20, y: 20, width: 208, height: 208))])])      // 311 per inch
        }
        let a = doc("lossless.pdf", fine), b = doc("jpeg.pdf", asJPEG)
        let kinds = try [a, b].map { try PDFHandler.inventory($0, tools: Movies.tools, workFolder: t.sub("i-" + $0.lastPathComponent)).first?.filter }
        try #require(kinds == ["/FlateDecode", "/DCTDecode"])
        let s = try PDFCompare.compare(a, b)
        #expect(s.mean > 0.99 && s.worst > 0.9)
        // The page check itself asks for both ways of drawing the page, too.
        #expect(try PDFCompare.failingPages(a, b, pages: [1]) { $0.mean > 0.99 && $0.worst > 0.9 } == [])
    }

    @Test func testPagesWhoseSizesDifferByAHairAreStillCompared() throws {
        // 841.92 points is exactly 1754 pixels. A copy whose number is a hair larger must not count as another page size.
        func doc(_ name: String, _ height: Double) -> URL {
            PDFs.make(t.url.appendingPathComponent(name), [PDFs.Page(text: "A4", box: CGRect(x: 0, y: 0, width: 595.2, height: height))])
        }
        let a = doc("a.pdf", 841.92), b = doc("b.pdf", 841.9201)
        #expect(PDFHandler.pagesMatch(a, b))
        let s = try PDFCompare.compare(a, b)
        #expect(s.mean > 0.99 && s.worst > 0.9)
    }

    @Test func testFailingPagesNamesOnlyThePagesThatDiffer() throws {
        func doc(_ name: String, _ second: Pattern) -> URL {
            PDFs.make(t.url.appendingPathComponent(name), [.photo, second, .photo].map { p in
                PDFs.Page(text: "Same words", pictures: [PDFs.Placement(image: Pictures.image(p, 600, 450), rect: CGRect(x: 20, y: 20, width: 320, height: 240))]) })
        }
        let a = doc("a.pdf", .photo), b = doc("b.pdf", .flat)
        #expect(try PDFCompare.failingPages(a, b, pages: [1, 2, 3]) { $0.worst >= 0.8 } == [2])
        #expect(try PDFCompare.failingPages(a, b, pages: [1, 3]) { $0.worst >= 0.8 } == [])
        #expect(try PDFCompare.failingPages(a, a, pages: [1, 2, 3]) { $0.worst >= 0.8 } == [])
    }

    // A stronger level gives sharpness away on purpose. Its pages are compared from further away, so that lost
    // sharpness passes and a picture that changed still does not.
    @Test func testALookFromFurtherAwayForgivesLostSharpnessButNotAChangedPicture() throws {
        func doc(_ name: String, _ image: CGImage) -> CGPDFDocument? {
            CGPDFDocument(PDFs.make(t.url.appendingPathComponent(name), [PDFs.Page(text: "Same words", pictures: [
                PDFs.Placement(image: image, rect: CGRect(x: 20, y: 20, width: 288, height: 216))])]) as CFURL)
        }
        // Small dark marks like lettering, 300 pixels per inch on the page.
        let sharp = Pictures.lettering(1200, 900)
        let a = try #require(doc("sharp.pdf", sharp))
        let soft = try #require(doc("soft.pdf", Pictures.resized(sharp, 440, 330)))            // the same at 110 per inch
        let stained = try #require(doc("stained.pdf", Pictures.lettering(1200, 900, stain: true)))
        func best(_ b: CGPDFDocument, _ dpi: Double) throws -> Similarity {
            try #require(PDFCompare.scores(a, b, page: 1, dpi: dpi)?.max { $0.worst < $1.worst })
        }
        // From close up the soft copy does not pass the limit of the gentle levels. From further away it does.
        #expect(try best(soft, 150).worst < 0.80)
        #expect(try best(soft, 75).worst > 0.85)
        #expect(try best(soft, 75).mean > 0.97)
        // A stain over part of the picture fails from any distance.
        #expect(try best(stained, 150).worst < 0.5)
        #expect(try best(stained, 75).worst < 0.5)
        // Without a resolution the comparison is the one of the gentle levels.
        #expect(PDFCompare.scores(a, soft, page: 1) == PDFCompare.scores(a, soft, page: 1, dpi: 150))
        #expect(PDFCompare.pixelSize(of: try #require(a.page(at: 1)), dpi: 75)?.width == 375)
    }

    // The second drawing is made at 300 per inch or more and averaged down, from whatever distance the page is
    // looked at. Averaging is what makes a look from further away an honest one.
    @Test func testTheLargerDrawingIsMadeAtThreeHundredPerInchOrMore() {
        // A letter-size page is 1650, 1210, 825 and 550 pixels long at these distances.
        #expect(PDFCompare.oversample(for: 150, longSide: 1650) == 2)
        #expect(PDFCompare.oversample(for: 110, longSide: 1210) == 3)
        #expect(PDFCompare.oversample(for: 75, longSide: 825) == 4)
        #expect(PDFCompare.oversample(for: 50, longSide: 550) == 6)
        #expect(PDFCompare.oversample(for: 400, longSide: 3000) == 2)
        // A poster is the exception: no drawing grows past 6000 pixels, which is what the check drew before.
        // It is still drawn at twice the compared size at least.
        #expect(PDFCompare.oversample(for: 50, longSide: 2350) == 2)
        #expect(PDFCompare.oversample(for: 50, longSide: 1400) == 4)
        #expect(PDFCompare.oversample(for: 75, longSide: 3000) == 2)
        for (dpi, side) in [(50.0, 550), (50, 1001), (50, 2350), (75, 825), (75, 1600), (75, 3000), (150, 3000)] {
            #expect(side * PDFCompare.oversample(for: dpi, longSide: side) <= 6000, "\(dpi) \(side)")
        }
    }

    @Test func testFailingPagesLooksFromTheDistanceItIsGiven() throws {
        let sharp = Pictures.lettering(1200, 900)
        func doc(_ name: String, _ image: CGImage) -> URL {
            PDFs.make(t.url.appendingPathComponent(name), [PDFs.Page(text: "Same words", pictures: [
                PDFs.Placement(image: image, rect: CGRect(x: 20, y: 20, width: 288, height: 216))])])
        }
        let a = doc("sharp.pdf", sharp), soft = doc("soft.pdf", Pictures.resized(sharp, 440, 330))
        #expect(try PDFCompare.failingPages(a, soft, pages: [1]) { $0.worst >= 0.8 } == [1])
        #expect(try PDFCompare.failingPages(a, soft, pages: [1], dpi: 75) { $0.worst >= 0.8 } == [])
    }

    @Test func testDifferentPageCountsThrow() {
        let a = PDFs.make(t.url.appendingPathComponent("a.pdf"), [PDFs.Page(text: "one")])
        let b = PDFs.make(t.url.appendingPathComponent("b.pdf"), [PDFs.Page(text: "one"), PDFs.Page(text: "two")])
        #expect(throws: SlimError.self) { try PDFCompare.compare(a, b) }
    }

    @Test func testSampledPagesAreEvenlySpreadAndCapped() {
        #expect(PDFCompare.sampledPages(of: 5) == [1, 2, 3, 4, 5])
        let many = PDFCompare.sampledPages(of: 100)
        #expect(many.count == 12 && many.first == 1 && many.last == 100 && many == many.sorted() && Set(many).count == 12)
        #expect(PDFCompare.sampledPages(of: 0) == [])
    }
}
