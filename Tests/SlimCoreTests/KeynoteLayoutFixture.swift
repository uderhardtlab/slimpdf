import CoreGraphics
import Foundation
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
