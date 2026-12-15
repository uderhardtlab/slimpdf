import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SlimCore

/// Writes protobuf bytes for the tests. Field numbers follow what S5 found in real decks (docs/findings.md).
enum PB {
    static func varint(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = [], n = value
        while n >= 128 { out.append(UInt8(n & 127 | 128)); n >>= 7 }
        return out + [UInt8(n)]
    }
    /// A whole-number field.
    static func v(_ number: Int, _ value: UInt64) -> [UInt8] { varint(UInt64(number << 3)) + varint(value) }
    /// A field that holds bytes: a nested message or text.
    static func m(_ number: Int, _ body: [UInt8]) -> [UInt8] { varint(UInt64(number << 3 | 2)) + varint(UInt64(body.count)) + body }
    static func s(_ number: Int, _ text: String) -> [UInt8] { m(number, Array(text.utf8)) }
    static func f(_ number: Int, _ value: Float) -> [UInt8] {
        varint(UInt64(number << 3 | 5)) + withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
    }
    static func d(_ number: Int, _ value: Double) -> [UInt8] {
        varint(UInt64(number << 3 | 1)) + withUnsafeBytes(of: value.bitPattern.littleEndian) { Array($0) }
    }
    /// A reference to another record: a message whose field 1 is the id.
    static func ref(_ number: Int, _ id: UInt64) -> [UInt8] { m(number, v(1, id)) }
    static func size(_ number: Int, _ w: Float, _ h: Float) -> [UInt8] { m(number, f(1, w) + f(2, h)) }
    static func packed(_ number: Int, _ values: [UInt64]) -> [UInt8] { m(number, values.flatMap(varint)) }
}

struct TestMessage {
    var type: Int
    var payload: [UInt8]
    var dataRefs: [UInt64] = []
    var objectRefs: [UInt64] = []
    /// Extra bytes for the message header, to stand in for the fields a patch message carries.
    var extraInfo: [UInt8] = []
}

/// One archive: length, header (id, one entry per message), then the payloads.
func iwaArchive(_ id: UInt64, _ messages: [TestMessage], merge: Bool = false) -> [UInt8] {
    var info = PB.v(1, id)
    for msg in messages {
        var mi = PB.v(1, UInt64(msg.type)) + PB.packed(2, [1, 0, 5]) + PB.v(3, UInt64(msg.payload.count))
        if !msg.objectRefs.isEmpty { mi += PB.packed(5, msg.objectRefs) }
        if !msg.dataRefs.isEmpty { mi += PB.packed(6, msg.dataRefs) }
        info += PB.m(2, mi + msg.extraInfo)
    }
    if merge { info += PB.v(3, 1) }
    return PB.varint(UInt64(info.count)) + info + messages.flatMap(\.payload)
}

/// An `.iwa` file that decodes to `raw`: chunks of at most 65536 bytes, each one plain Snappy literal.
func iwaFile(_ raw: [UInt8]) -> Data {
    var out: [UInt8] = []
    var p = 0
    while p < raw.count {
        let piece = Array(raw[p..<min(raw.count, p + 65_536)])
        p += piece.count
        var body = PB.varint(UInt64(piece.count))
        let m = piece.count - 1
        if m < 60 { body.append(UInt8(m << 2)) }
        else if m < 1 << 8 { body += [60 << 2, UInt8(m)] }
        else { body += [61 << 2, UInt8(m & 255), UInt8(m >> 8)] }
        body += piece
        out += [0, UInt8(body.count & 255), UInt8(body.count >> 8 & 255), UInt8(body.count >> 16)] + body
    }
    return Data(out)
}

/// Builds the index of a made-up Keynote deck, record by record.
final class LayoutDeck {
    private(set) var archives: [[UInt8]] = []
    private var datas: [[UInt8]] = []
    private var nextID: UInt64 = 1000
    private var nextData: UInt64 = 10

    func id() -> UInt64 { nextID += 1; return nextID }

    @discardableResult func add(_ type: Int, _ payload: [UInt8], data: [UInt64] = [], id given: UInt64? = nil) -> UInt64 {
        let i = given ?? id()
        archives.append(iwaArchive(i, [TestMessage(type: type, payload: payload, dataRefs: data)]))
        return i
    }

    /// Adds one archive exactly as given.
    func addRaw(_ archive: [UInt8]) { archives.append(archive) }

    /// The show record with the slide size.
    @discardableResult func show(_ w: Float = 1920, _ h: Float = 1080) -> UInt64 { add(2, PB.ref(2, 1) + PB.size(4, w, h)) }

    func slide() -> UInt64 { add(5, PB.s(1, "slide")) }

    /// position, size, flags, angle, then the parent.
    static func drawable(parent: UInt64?, size: (Float, Float)?) -> [UInt8] {
        var geometry = PB.size(1, 10, 20)
        if let size { geometry += PB.size(2, size.0, size.1) }
        geometry += PB.v(3, 3) + PB.f(4, 0)
        var d = PB.m(1, geometry)
        if let parent { d += PB.ref(2, parent) }
        return d
    }

    func group(in parent: UInt64?, size: (Float, Float) = (700, 500), id given: UInt64? = nil) -> UInt64 {
        add(3008, PB.m(1, Self.drawable(parent: parent, size: size)), id: given)
    }

    /// A mask belongs to a picture and holds the visible part, in the picture's own space.
    func mask(of picture: UInt64, size: (Float, Float)) -> UInt64 { add(3006, PB.m(1, Self.drawable(parent: picture, size: size))) }

    @discardableResult
    func picture(_ data: UInt64, thumbnail: UInt64? = nil, in parent: UInt64?, size: (Float, Float)?, mask: UInt64? = nil, id given: UInt64? = nil) -> UInt64 {
        var p = PB.m(1, Self.drawable(parent: parent, size: size)) + PB.size(9, 4000, 3000)
        if let mask { p += PB.ref(5, mask) }
        p += PB.ref(11, data)
        if let thumbnail { p += PB.ref(12, thumbnail) }
        return add(3005, p, data: [data] + (thumbnail.map { [$0] } ?? []), id: given)
    }

    @discardableResult
    func movie(_ data: UInt64, poster: UInt64? = nil, in parent: UInt64?, size: (Float, Float)?) -> UInt64 {
        var p = PB.m(1, Self.drawable(parent: parent, size: size)) + PB.ref(14, data)
        if let poster { p += PB.ref(15, poster) }
        return add(3007, p + PB.size(21, 1280, 720), data: [data] + (poster.map { [$0] } ?? []))
    }

    static func buildPayload(target: UInt64?, kind: String?, effect: String?, scale: Double?) -> [UInt8] {
        var animation: [UInt8] = []
        if let kind { animation += PB.s(1, kind) }
        if let effect { animation += PB.s(2, effect) }
        animation += PB.d(3, 1)
        var attributes = PB.v(4, 1)
        if let scale { attributes += PB.d(11, scale) }
        attributes += PB.v(13, 3) + PB.d(17, 60) + PB.m(18, animation)
        var p: [UInt8] = []
        if let target { p += PB.ref(1, target) }
        return p + PB.s(2, "All at Once") + PB.d(3, 0) + PB.m(4, attributes) + PB.v(5, 1)
    }

    /// An animation on a drawable. `patched` adds the second message Keynote uses to amend a record.
    @discardableResult
    func build(on target: UInt64?, kind: String? = "Action", effect: String? = "apple:action-scale", scale: Double? = nil, patched: Bool = false) -> UInt64 {
        let i = id()
        var messages = [TestMessage(type: 8, payload: Self.buildPayload(target: target, kind: kind, effect: effect, scale: scale))]
        if patched {
            messages.append(TestMessage(type: 0, payload: PB.m(18, PB.s(2, "apple:appear")), extraInfo: PB.v(7, 0) + PB.m(8, [1]) + PB.m(9, [1])))
        }
        archives.append(iwaArchive(i, messages, merge: patched))
        return i
    }

    /// Registers a media file in the deck's own list and returns its data id.
    func data(_ fileName: String, digest: Data? = nil, preferredOnly: Bool = false, id given: UInt64? = nil) -> UInt64 {
        nextData += 1
        let i = given ?? nextData
        let d = digest ?? sha1(Data(fileName.utf8))
        var info = PB.v(1, i) + PB.m(2, [UInt8](d)) + PB.s(3, preferredOnly ? fileName : "preferred-" + fileName)
        if !preferredOnly { info += PB.s(4, fileName) }
        datas.append(info + PB.v(18, 1234))
        return i
    }

    static func digest(_ fileName: String) -> Data { sha1(Data(fileName.utf8)) }

    /// The media list (type 11006) as one archive.
    var metadataArchive: [UInt8] {
        iwaArchive(1, [TestMessage(type: 11006, payload: PB.v(1, 99_999) + datas.flatMap { PB.m(4, $0) })])
    }

    func records() throws -> [IWARecord] {
        try IWAReader.records(Data(archives.flatMap { $0 })) + IWAReader.records(Data(metadataArchive))
    }

    func layout() throws -> KeynoteLayout? { KeynoteLayout(records: try records()) }

    /// Writes `Index/Document.iwa` and `Index/Metadata.iwa` below `root`.
    func write(to root: URL) {
        let index = root.appendingPathComponent("Index")
        try! FileManager.default.createDirectory(at: index, withIntermediateDirectories: true)
        try! iwaFile(archives.flatMap { $0 }).write(to: index.appendingPathComponent("Document.iwa"))
        try! iwaFile(metadataArchive).write(to: index.appendingPathComponent("Metadata.iwa"))
    }
}

/// A stand-in Keynote file with real media and a real, readable index: the slide layout says how large
/// each picture and the movie are shown.
final class LayoutKeynoteFixture {
    let t = TempDir("keylayout")
    let form: KeynoteForm
    let input: URL
    let source: URL
    let names = ["Data/big-1.jpg", "Data/twice-2.jpg", "Data/grow-3.jpg", "Data/fill-4.jpg", "Data/scan-5.tif", "Data/film-6.mov", "Data/poster-7.png",
                 "Data/big-small-8.jpg", "Data/lean-9.jpg", "Index/Document.iwa", "Index/Metadata.iwa", "Index/Slide-77.iwa", "Metadata/x.plist", "preview.jpg"]
    var digests: [String: Data] = [:]

    /// - Parameter brokenIndex: one index file is unreadable, so nothing about the layout is certain.
    init(_ form: KeynoteForm, brokenIndex: Bool = false) {
        self.form = form
        source = t.sub("source")
        let fm = FileManager.default
        for d in ["Data", "Index", "Metadata"] { try! fm.createDirectory(at: source.appendingPathComponent(d), withIntermediateDirectories: true) }
        let data = source.appendingPathComponent("Data")
        let heavy: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.97]
        Pictures.write([Pictures.image(.photo, 4000, 3000)], .jpeg, to: data.appendingPathComponent("big-1.jpg"), properties: heavy)
        Pictures.write([Pictures.image(.photo, 3000, 2000)], .jpeg, to: data.appendingPathComponent("twice-2.jpg"), properties: heavy)
        Pictures.write([Pictures.image(.photo, 3200, 2400)], .jpeg, to: data.appendingPathComponent("grow-3.jpg"), properties: heavy)
        // Not the same bytes as big-1: Keynote knows a file by its checksum, and two files with one checksum are left alone.
        Pictures.write([Pictures.image(.photo, 4400, 3300)], .jpeg, to: data.appendingPathComponent("fill-4.jpg"), properties: heavy)
        Pictures.write([Pictures.image(.photo, 2000, 1600)], .tiff, to: data.appendingPathComponent("scan-5.tif"), properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]])
        Movies.make(data.appendingPathComponent("film-6.mov"), seconds: 1, size: "1280x720", video: ["-c:v", "prores_ks", "-profile:v", "2"])
        Pictures.write([Pictures.image(.photo, 1280, 720)], .png, to: data.appendingPathComponent("poster-7.png"))
        Pictures.write([Pictures.image(.photo, 256, 192)], .jpeg, to: data.appendingPathComponent("big-small-8.jpg"), properties: heavy)
        Pictures.write([Pictures.image(.photo, 500, 400)], .jpeg, to: data.appendingPathComponent("lean-9.jpg"), properties: [kCGImageDestinationLossyCompressionQuality: 0.6])
        try! Data("<plist><dict/></plist>".utf8).write(to: source.appendingPathComponent("Metadata/x.plist"))
        Pictures.write([Pictures.image(.flat, 64, 48)], .jpeg, to: source.appendingPathComponent("preview.jpg"))

        // The index: a 1920 x 1080 slide. At Balanced one point is 1.5 pixels.
        let deck = LayoutDeck()
        var ids: [String: UInt64] = [:]
        for n in names where n.hasPrefix("Data/") {
            let d = sha1(try! Data(contentsOf: source.appendingPathComponent(n)))
            digests[n] = d
            ids[n] = deck.data((n as NSString).lastPathComponent, digest: d)
        }
        func id(_ n: String) -> UInt64 { ids["Data/" + n]! }
        deck.show(1920, 1080)
        let slide = deck.slide(), second = deck.slide()
        deck.picture(id("big-1.jpg"), thumbnail: id("big-small-8.jpg"), in: slide, size: (400, 300))
        deck.picture(id("twice-2.jpg"), in: deck.group(in: slide), size: (200, 133))
        deck.picture(id("twice-2.jpg"), in: second, size: (1000, 666))
        let grow = deck.picture(id("grow-3.jpg"), in: slide, size: (240, 180))
        deck.build(on: grow, scale: 2)
        deck.build(on: grow, kind: "In", effect: "apple:dissolve")
        deck.picture(id("fill-4.jpg"), in: slide, size: (100, 75))
        deck.add(2025, PB.ref(3, id("fill-4.jpg")), data: [id("fill-4.jpg")])          // also a shape's fill: cannot tell
        deck.picture(id("scan-5.tif"), in: second, size: (800, 640))
        deck.movie(id("film-6.mov"), poster: id("poster-7.png"), in: slide, size: (200, 112.5))
        deck.picture(id("lean-9.jpg"), in: slide, size: (500, 400))
        deck.write(to: source)
        // Keynote keeps each slide in a file of its own; any other record will do here.
        let extra = brokenIndex ? Data([0, 3, 0, 0, 50, 5 << 2, 1]) : iwaFile(iwaArchive(900_000, [TestMessage(type: 2001, payload: PB.s(3, "text"))]))
        try! extra.write(to: source.appendingPathComponent("Index/Slide-77.iwa"))

        input = t.url.appendingPathComponent("Layout Vortrag.key")
        switch form {
        case .singleFile:
            try! ZipArchive.create(from: source, entries: names.map { ZipEntry(name: $0, stored: true, size: 0, dosTime: 0x6000, dosDate: 0x5821, madeBy: 62) }, to: input)
        case .folder:
            try! fm.createDirectory(at: input, withIntermediateDirectories: true)
            for top in ["Data", "Metadata", "preview.jpg"] { try! fm.copyItem(at: source.appendingPathComponent(top), to: input.appendingPathComponent(top)) }
            try! ZipArchive.create(from: source, entries: names.filter { $0.hasPrefix("Index/") }.map { ZipEntry(name: $0, stored: true, size: 0, madeBy: 62) },
                                   to: input.appendingPathComponent("Index.zip"))
        }
    }
}

/// A layout deck shrunk once at Balanced, then its copy shrunk again. Shared by the tests.
final class ShrunkLayoutKeynote: @unchecked Sendable {
    static let single = ShrunkLayoutKeynote(.singleFile)
    static let folder = ShrunkLayoutKeynote(.folder)
    static let brokenIndex = ShrunkLayoutKeynote(.singleFile, brokenIndex: true, again: false)
    let fixture: LayoutKeynoteFixture
    let output: URL, unpacked: URL
    let report: Report
    /// The report of shrinking the copy once more. nil when that was not run.
    let second: Report?
    let inputBefore: [String: Data]

    init(_ form: KeynoteForm, brokenIndex: Bool = false, again: Bool = true) {
        fixture = LayoutKeynoteFixture(form, brokenIndex: brokenIndex)
        inputBefore = ShrunkKeynote.snapshot(fixture.input)
        output = fixture.t.url.appendingPathComponent("out.key")
        report = try! KeynoteHandler.shrink(input: fixture.input, output: output,
                                            context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: fixture.t.sub("work")))
        unpacked = fixture.t.sub("unpacked")
        if form == .singleFile { try! ZipArchive.extract(output, to: unpacked) }
        else {
            for item in try! FileManager.default.contentsOfDirectory(atPath: output.path) where item != "Index.zip" {
                try! FileManager.default.copyItem(at: output.appendingPathComponent(item), to: unpacked.appendingPathComponent(item))
            }
            try! ZipArchive.extract(output.appendingPathComponent("Index.zip"), to: unpacked)
        }
        second = again ? try! KeynoteHandler.shrink(input: output, output: fixture.t.url.appendingPathComponent("again.key"),
                                                    context: HandlerContext(level: .balanced, tools: Movies.tools, workFolder: fixture.t.sub("work2"))) : nil
    }
    func data(_ name: String) -> Data { (try? Data(contentsOf: unpacked.appendingPathComponent(name))) ?? Data() }
    func original(_ name: String) -> Data { try! Data(contentsOf: fixture.source.appendingPathComponent(name)) }
    func pixels(_ name: String) -> [Int] { Pictures.read(data(name)).map { [$0.image.width, $0.image.height] } ?? [] }
}

extension ShrunkLayoutKeynote: CustomTestStringConvertible {
    var testDescription: String { fixture.form == .singleFile ? "single file" : "folder" }
}
