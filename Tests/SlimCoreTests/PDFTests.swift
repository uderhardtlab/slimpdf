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
    @Test func testAFailingPageGetsItsOwnPicturesBackAndTheRestStaysSmall() throws {
        let t = TempDir()
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("in.pdf")), out = t.url.appendingPathComponent("o.pdf")
        let asked = Locked<[[Int]]>([])
        let pageTwoFailsOnce: PDFHandler.PageCheck = { _, _, pages in
            let n: Int = asked.update { $0.append(pages); return $0.count }
            return n == 1 ? [2] : []
        }
        let report = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")), check: pageTwoFailsOnce)
        // First every page with a changed picture is looked at, then only the page that failed.
        #expect(asked.value.count == 2 && asked.value[0].contains(1) && asked.value[0].contains(2) && asked.value[1] == [2])
        let after = try PDFHandler.inventory(out, tools: Movies.tools, workFolder: t.sub("inv")).sorted { $0.w > $1.w }
        // Page 2 shows the 600 pixel picture: it is back as it was (not a JPEG). The big photo of page 1 is still shrunk.
        #expect(after.count == 2 && after[0].w == 600 && after[0].filter != "/DCTDecode")
        #expect(after[1].w == 400 && after[1].filter == "/DCTDecode")
        #expect(report.items.filter { $0.action == .shrunk }.count == 1)
        #expect(report.items.contains { $0.action == .kept(reason: "page check") })
        #expect(PDFHandler.marker(of: out) == .balanced)
        #expect(size(out) < size(input))
    }

    @Test func testAPageThatStaysDifferentWithItsOwnPicturesIsAnError() {
        let t = TempDir()
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("in.pdf")), out = t.url.appendingPathComponent("o.pdf")
        let alwaysPageThree: PDFHandler.PageCheck = { _, _, _ in [3] }      // page 3 has no picture at all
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
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w"))) { _, _, pages in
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
