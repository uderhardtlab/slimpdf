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

    @Test func testGuardFailureRetriesGentlerThenThrows() {
        let t = TempDir()
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("in.pdf")), out = t.url.appendingPathComponent("o.pdf")
        let calls = Locked<Int>(0)
        let bad: PDFHandler.Comparer = { _, _ in calls.update { $0 += 1 }; return Similarity(mean: 0.5, worst: 0.1) }
        #expect(throws: SlimError.qualityNotMet) {
            try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")), compare: bad)
        }
        #expect(calls.value == 2)          // Balanced, then once more at Gentle
        #expect(!exists(out))
        #expect(throws: SlimError.qualityNotMet) {
            try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .gentle, tools: Movies.tools, workFolder: t.sub("w2")), compare: bad)
        }
        #expect(calls.value == 3)          // nothing gentler than Gentle
    }

    @Test func testGentlerRetryThatPassesIsKeptAndMarkedGentle() throws {
        let t = TempDir()
        let input = PDFs.pictureHeavy(t.url.appendingPathComponent("in.pdf")), out = t.url.appendingPathComponent("o.pdf")
        let calls = Locked<Int>(0)
        let once: PDFHandler.Comparer = { _, _ in
            let n: Int = calls.update { $0 += 1; return $0 }
            return n == 1 ? Similarity(mean: 0.5, worst: 0.1) : Similarity(mean: 1, worst: 1)
        }
        _ = try PDFHandler.shrink(input: input, output: out, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("w")), compare: once)
        #expect(PDFHandler.marker(of: out) == .gentle)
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
