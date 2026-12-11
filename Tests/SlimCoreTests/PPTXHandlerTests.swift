import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SlimCore

extension PPTXFixture {
    /// Zips the package folder into a .pptx, content types first, as PowerPoint does.
    func zip(to url: URL, storedSuffixes: [String] = [".png", ".jpeg", ".jpg", ".avi", ".mp4", ".emf", ".tif"]) -> URL {
        let names = entryOrder.sorted { a, b in (a == "[Content_Types].xml" ? 0 : 1, entryOrder.firstIndex(of: a)!) < (b == "[Content_Types].xml" ? 0 : 1, entryOrder.firstIndex(of: b)!) }
        let entries = names.map { n in ZipEntry(name: n, stored: storedSuffixes.contains { n.hasSuffix($0) }, size: 0) }
        try! ZipArchive.create(from: root, entries: entries, to: url)
        return url
    }

    /// One slide with a photo-like PNG shown small, a PNG with real transparency, a heavy JPEG, an AVI clip and an EMF.
    static func mediaDeck() -> PPTXFixture {
        let f = PPTXFixture(extraDefaults: #"<Default Extension="jpeg" ContentType="image/jpeg"/><Default Extension="avi" ContentType="video/x-msvideo"/><Default Extension="emf" ContentType="image/x-emf"/>"#)
        let dir = f.root.appendingPathComponent("ppt/media")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Pictures.write([Pictures.image(.photo, 1200, 1200)], .png, to: dir.appendingPathComponent("image1.png"))
        // Photo-like detail with a see-through fade: too detailed to pack well, so fewer pixels is a real gain.
        let cutout = Pictures.make(1800, 1800, alpha: true) { x, y in
            let fx = Double(x), fy = Double(y)
            func ch(_ c: Double) -> UInt8 { UInt8(max(0, min(255, 128 + 60 * sin(fx * 0.043 + c) + 50 * sin(fy * 0.037 + c) + 14 * sin(fx * 0.37 + fy * 0.29 + c)))) }
            return (ch(0), ch(2), ch(4), UInt8(min(255, y / 6)))
        }
        Pictures.write([cutout], .png, to: dir.appendingPathComponent("image2.png"))
        Pictures.write([Pictures.image(.photo, 1600, 1200)], .jpeg, to: dir.appendingPathComponent("image3.jpeg"), properties: [kCGImageDestinationLossyCompressionQuality: 0.97])
        Movies.make(dir.appendingPathComponent("media1.avi"), seconds: 1, size: "320x240", video: ["-c:v", "mpeg4", "-q:v", "2"])
        try! Data([1, 0, 0, 0, 108, 0, 0, 0] + [UInt8](repeating: 9, count: 5000)).write(to: dir.appendingPathComponent("image4.emf"))
        for n in ["image1.png", "image2.png", "image3.jpeg", "media1.avi", "image4.emf"] { f.write("ppt/media/" + n, try! Data(contentsOf: dir.appendingPathComponent(n))) }
        let inch = 914_400
        let video = #"<a:videoFile r:link="rId8"/><p:extLst><p:ext uri="{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}"><p14:media xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" r:embed="rId9"/></p:ext></p:extLst>"#
        let shapes = pic(id: 2, rId: "rId1", cx: 2 * inch, cy: 2 * inch)
            + pic(id: 3, rId: "rId2", cx: 2 * inch, cy: 2 * inch)
            + pic(id: 4, rId: "rId3", cx: 3 * inch, cy: 2 * inch + inch / 4)
            + pic(id: 5, rId: "rId4", cx: inch, cy: inch)
            + pic(id: 6, rId: "rId2", cx: 4 * inch, cy: 3 * inch, extra: video)
        f.addPart("ppt/slides/slide1.xml", shapes: shapes, rels: [
            ("rId1", imageType, "../media/image1.png", false), ("rId2", imageType, "../media/image2.png", false),
            ("rId3", imageType, "../media/image3.jpeg", false), ("rId4", imageType, "../media/image4.emf", false),
            ("rId8", videoType, "../media/media1.avi", false), ("rId9", mediaType, "../media/media1.avi", false)])
        return f
    }
}

/// The deck is shrunk once and shared: the tests only look at the result.
final class ShrunkDeck: @unchecked Sendable {
    static let shared = ShrunkDeck()
    let fixture = PPTXFixture.mediaDeck()
    let t = TempDir("pptx-out")
    let input: URL, output: URL, unpacked: URL
    let report: Report
    let events: [ProgressEvent]

    init() {
        input = fixture.zip(to: t.url.appendingPathComponent("Vortrag über Zellen.pptx"))
        output = t.url.appendingPathComponent("out.pptx")
        unpacked = t.sub("unpacked")
        let log = EventLog()
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("work"), progress: { log.add($0) })
        report = try! PPTXHandler.shrink(input: input, output: output, context: context)
        try! ZipArchive.extract(output, to: unpacked)
        events = log.all
    }
    func data(_ path: String) -> Data? { try? Data(contentsOf: unpacked.appendingPathComponent(path)) }
    func text(_ path: String) -> String { String(decoding: data(path) ?? Data(), as: UTF8.self) }
    func original(_ path: String) -> Data { try! Data(contentsOf: fixture.root.appendingPathComponent(path)) }
}

final class EventLog: @unchecked Sendable {
    private var items: [ProgressEvent] = []
    private let lock = NSLock()
    func add(_ e: ProgressEvent) { lock.lock(); items.append(e); lock.unlock() }
    var all: [ProgressEvent] { lock.lock(); defer { lock.unlock() }; return items }
}

@Suite struct PPTXHandlerTests {
    let d = ShrunkDeck.shared

    @Test func testPhotoPNGBecomesJPGAndRelsFollow() throws {
        let jpg = try #require(d.data("ppt/media/image1.jpg"))
        #expect(MediaSniffer.type(ofHeader: [UInt8](jpg.prefix(32))) == .jpeg)
        #expect(d.data("ppt/media/image1.png") == nil)
        #expect(d.text("ppt/slides/_rels/slide1.xml.rels").contains(#"Id="rId1" Type="\#(PPTXFixture.imageType)" Target="../media/image1.jpg""#))
        // Shown at 2 inches: 440 pixels at 220 per inch.
        let back = try #require(Pictures.read(jpg))
        #expect(back.image.width == 440 && back.image.height == 440)
    }

    @Test func testAlphaPNGStaysPNG() throws {
        let png = try #require(d.data("ppt/media/image2.png"))
        let back = try #require(Pictures.read(png))
        #expect(MediaSniffer.type(ofHeader: [UInt8](png.prefix(32))) == .png)
        #expect(ImageShrinker.hasRealAlpha(back.image))
        // Its largest use is the 4 x 3 inch poster frame of the movie.
        #expect(back.image.width == 880)
        #expect(png.count < d.original("ppt/media/image2.png").count)
    }

    @Test func testHeavyJPEGIsDownscaledAndKeepsItsName() throws {
        let jpg = try #require(d.data("ppt/media/image3.jpeg"))
        let back = try #require(Pictures.read(jpg))
        #expect(back.image.width == 660 && back.image.height == 495)
        #expect(jpg.count < d.original("ppt/media/image3.jpeg").count / 2)
    }

    @Test func testAVIBecomesMP4H264() throws {
        #expect(d.data("ppt/media/media1.avi") == nil)
        let p = try MovieShrinker.probe(d.unpacked.appendingPathComponent("ppt/media/media1.mp4"), tools: Movies.tools)
        #expect(p.codec == "h264" && p.pixelFormat == "yuv420p")
        let rels = d.text("ppt/slides/_rels/slide1.xml.rels")
        #expect(rels.contains(#"Id="rId8" Type="\#(PPTXFixture.videoType)" Target="../media/media1.mp4""#))
        #expect(rels.contains(#"Id="rId9" Type="\#(PPTXFixture.mediaType)" Target="../media/media1.mp4""#))
    }

    @Test func testEMFUntouched() {
        #expect(d.data("ppt/media/image4.emf") == d.original("ppt/media/image4.emf"))
    }

    @Test func testSlideXMLIdentical() {
        for path in ["ppt/slides/slide1.xml", "ppt/presentation.xml", "_rels/.rels"] {
            #expect(d.data(path) == d.original(path), "\(path)")
        }
    }

    @Test func testEveryRelationshipTargetExists() throws {
        let package = try PPTXPackage(root: d.unpacked)
        for part in package.partsWithRelationships() {
            for r in package.relationships(of: part) {
                guard let target = r.target else { continue }
                #expect(exists(d.unpacked.appendingPathComponent(target)), "\(part) -> \(target)")
            }
        }
    }

    @Test func testContentTypesDeclareJpgAndMp4() {
        let types = d.text("[Content_Types].xml")
        #expect(types.contains(#"<Default Extension="jpg" ContentType="image/jpeg"/>"#))
        #expect(types.contains(#"<Default Extension="mp4" ContentType="video/mp4"/>"#))
    }

    @Test func testOutputSmaller() {
        #expect(size(d.output) < size(d.input) / 2)
    }

    @Test func testOrderAndStorageAreMirrored() throws {
        let before = try ZipArchive.list(d.input), after = try ZipArchive.list(d.output)
        let renamed = ["ppt/media/image1.png": "ppt/media/image1.jpg", "ppt/media/media1.avi": "ppt/media/media1.mp4"]
        #expect(after.map(\.name) == before.map { renamed[$0.name] ?? $0.name })
        #expect(after.map(\.stored) == before.map(\.stored))
        #expect(after.first?.name == "[Content_Types].xml")
    }

    @Test func testOriginalIsNotChanged() throws {
        // The input was built from the fixture folder, which nothing may have touched either.
        let again = d.t.url.appendingPathComponent("again.pptx")
        _ = d.fixture.zip(to: again)
        #expect(try Data(contentsOf: again) == Data(contentsOf: d.input))
    }

    @Test func testReportListsWhatHappened() {
        let names = Dictionary(uniqueKeysWithValues: d.report.items.map { ($0.name, $0) })
        #expect(names["image1.png"]?.action == .shrunk && names["image1.png"]?.kind == .picture)
        #expect(names["image3.jpeg"]?.action == .shrunk)
        #expect(names["media1.avi"]?.action == .shrunk && names["media1.avi"]?.kind == .movie)
        #expect(names["image4.emf"] == nil)
        #expect(d.report.saved(.picture) > 0 && d.report.saved(.movie) > 0)
        for item in d.report.items where item.action == .shrunk { #expect(item.newBytes < item.oldBytes) }
    }

    @Test func testProgressCountsPicturesAndMovies() {
        #expect(d.events.contains(.item(done: 3, total: 3, label: "picture")))
        #expect(d.events.contains(.item(done: 1, total: 1, label: "movie")))
    }

    @Test func testCancelThrowsCancelled() {
        let t = TempDir()
        let input = PPTXFixture.mediaDeck().zip(to: t.url.appendingPathComponent("in.pptx"))
        let output = t.url.appendingPathComponent("out.pptx")
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("work"), isCancelled: { true })
        #expect(throws: SlimError.cancelled) { try PPTXHandler.shrink(input: input, output: output, context: context) }
        #expect(!exists(output))
    }

    @Test func testMovieShownSmallIsScaledToItsFrame() throws {
        let t = TempDir()
        let f = PPTXFixture(extraDefaults: #"<Default Extension="mp4" ContentType="video/mp4"/>"#)
        let dir = f.root.appendingPathComponent("ppt/media")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Movies.make(dir.appendingPathComponent("media1.mp4"), seconds: 1, size: "1280x720", video: ["-c:v", "mpeg4", "-q:v", "2"])
        f.write("ppt/media/media1.mp4", try Data(contentsOf: dir.appendingPathComponent("media1.mp4")))
        f.write("ppt/media/image1.png", Data([1]))
        // Shown 2 inches wide: 440 pixels at 220 per inch, lifted to the floor of 640.
        f.addPart("ppt/slides/slide1.xml", shapes: PPTXFixture.pic(id: 2, rId: "rId1", cx: 1_828_800, cy: 1_028_700, extra: #"<a:videoFile r:link="rId2"/>"#),
                  rels: [("rId1", PPTXFixture.imageType, "../media/image1.png", false), ("rId2", PPTXFixture.videoType, "../media/media1.mp4", false)])
        let input = f.zip(to: t.url.appendingPathComponent("in.pptx")), output = t.url.appendingPathComponent("out.pptx")
        _ = try PPTXHandler.shrink(input: input, output: output, context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("work")))
        let unpacked = t.sub("u"); try ZipArchive.extract(output, to: unpacked)
        let p = try MovieShrinker.probe(unpacked.appendingPathComponent("ppt/media/media1.mp4"), tools: Movies.tools)
        #expect(p.width == 640 && p.height == 360 && p.codec == "h264")
    }

    // Review Focus 2: a deck with nothing to shrink still comes through whole.
    @Test func testDeckWithoutMediaComesThroughUnchanged() throws {
        let t = TempDir()
        let f = PPTXFixture()
        f.addPart("ppt/slides/slide1.xml", shapes: "")
        let input = f.zip(to: t.url.appendingPathComponent("text only.pptx")), output = t.url.appendingPathComponent("out.pptx")
        let report = try PPTXHandler.shrink(input: input, output: output, context: HandlerContext(level: .strong, tools: Movies.tools, workFolder: t.sub("work")))
        #expect(report.items.isEmpty)
        #expect(try ZipArchive.list(output).map(\.name) == ZipArchive.list(input).map(\.name))
    }

    // Review Focus 3
    @Test func testLockedAndBrokenFilesAreNamedAsSuch() {
        let t = TempDir()
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("work"))
        let locked = t.file("locked.pptx", [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + [UInt8](repeating: 0, count: 600))
        #expect(throws: SlimError.passwordProtected) { try PPTXHandler.shrink(input: locked, output: t.url.appendingPathComponent("a.pptx"), context: context) }
        let junk = t.file("junk.pptx", Array("not a deck at all, just some text that is long enough".utf8))
        #expect(throws: SlimError.damaged) { try PPTXHandler.shrink(input: junk, output: t.url.appendingPathComponent("b.pptx"), context: context) }
        // A real zip that is not a PowerPoint file.
        let src = t.sub("src"); try! Data("x".utf8).write(to: src.appendingPathComponent("a.txt"))
        let zip = t.url.appendingPathComponent("other.pptx")
        try! ZipArchive.create(from: src, entries: [ZipEntry(name: "a.txt", stored: true, size: 0)], to: zip)
        #expect(throws: SlimError.damaged) { try PPTXHandler.shrink(input: zip, output: t.url.appendingPathComponent("c.pptx"), context: context) }
        #expect(!exists(t.url.appendingPathComponent("a.pptx")) && !exists(t.url.appendingPathComponent("b.pptx")) && !exists(t.url.appendingPathComponent("c.pptx")))
    }
}
