import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SlimCore

func sha1(_ data: Data) -> Data { Data(Insecure.SHA1.hash(data: data)) }

/// One IWA chunk holding `raw` as a single Snappy literal, the plainest valid form.
func iwaChunk(_ raw: [UInt8]) -> [UInt8] {
    precondition(raw.count >= 61 && raw.count <= 65_536)
    var body: [UInt8] = []
    var n = raw.count
    while n >= 128 { body.append(UInt8(n & 127 | 128)); n >>= 7 }
    body.append(UInt8(n))
    body += [61 << 2, UInt8((raw.count - 1) & 255), UInt8((raw.count - 1) >> 8)] + raw
    return [0, UInt8(body.count & 255), UInt8(body.count >> 8 & 255), UInt8(body.count >> 16)] + body
}

@Suite struct IWAPatcherTests {
    @Test func testSnappyLiteralsAndCopiesDecode() throws {
        // "abcdefgh", copy 8 bytes from 8 back, a run made by an overlapping copy, then a 2-byte-offset copy.
        var stream: [UInt8] = [36]                                  // 36 bytes when decoded
        stream += [7 << 2] + Array("abcdefgh".utf8)                 // literal of 8
        stream += [UInt8((8 - 4) << 2 | 1), 8]                      // copy len 8, offset 8
        stream += [0 << 2] + Array("z".utf8)                        // literal of 1
        stream += [UInt8((11 - 4) << 2 | 1), 1]                     // copy len 11, offset 1: twelve z in a row
        stream += [UInt8((8 - 1) << 2 | 2), 28, 0]                  // copy len 8, offset 28 (two-byte form)
        let framed: [UInt8] = [0, UInt8(stream.count), 0, 0] + stream
        let patcher = try IWAPatcher(Data(framed))
        #expect(String(decoding: patcher.raw, as: UTF8.self) == "abcdefghabcdefgh" + String(repeating: "z", count: 12) + "abcdefgh")
    }

    @Test func testEncodeDecodeRoundTripKeepsChunking() throws {
        let a = (0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 7) }, b = (0..<900).map { UInt8(truncatingIfNeeded: $0 &* 13) }
        let patcher = try IWAPatcher(Data(iwaChunk(a) + iwaChunk(b)))
        #expect(patcher.raw == Data(a + b))
        let again = try IWAPatcher(patcher.encoded())
        #expect(again.raw == patcher.raw)
        #expect(again.chunkSizes == [65_536, 900])
    }

    @Test func testReplaceSwapsExactlyOneDigestEvenAcrossAChunkEdge() throws {
        let old = sha1(Data("old".utf8)), new = sha1(Data("new".utf8)), other = sha1(Data("other".utf8))
        // The digest starts 10 bytes before the end of the first chunk, so it straddles the edge.
        let first = [UInt8](repeating: 1, count: 65_526) + [UInt8](old.prefix(10))
        let second = [UInt8](old.suffix(10)) + [UInt8](repeating: 2, count: 300) + [UInt8](other)
        var patcher = try IWAPatcher(Data(iwaChunk(first) + iwaChunk(second)))
        #expect(patcher.count(of: old) == 1 && patcher.count(of: new) == 0 && patcher.count(of: other) == 1)
        let swapped = patcher.replace(old, with: new)
        #expect(swapped)
        #expect(patcher.count(of: old) == 0 && patcher.count(of: new) == 1 && patcher.count(of: other) == 1)
        let again = try IWAPatcher(patcher.encoded())
        #expect(again.count(of: new) == 1 && again.raw.count == 65_536 + 330)
        #expect(again.chunkSizes == [65_536, 330])
    }

    @Test func testReplaceRefusesWhenTheDigestIsMissingOrDoubled() throws {
        let old = sha1(Data("old".utf8)), new = sha1(Data("new".utf8))
        var none = try IWAPatcher(Data(iwaChunk([UInt8](repeating: 5, count: 200))))
        let first = none.replace(old, with: new)
        #expect(first == false)
        var twice = try IWAPatcher(Data(iwaChunk([UInt8](old) + [UInt8](repeating: 5, count: 100) + [UInt8](old))))
        let before = twice.raw
        let second = twice.replace(old, with: new)
        #expect(second == false)
        #expect(twice.raw == before)
    }

    @Test func testGarbageThrowsDamaged() {
        #expect(throws: SlimError.damaged) { try IWAPatcher(Data([9, 9, 9, 9, 9, 9, 9])) }
        #expect(throws: SlimError.damaged) { try IWAPatcher(Data([0, 200, 0, 0, 1, 2, 3])) }       // chunk longer than the file
        #expect(throws: SlimError.damaged) { try IWAPatcher(Data([0, 3, 0, 0, 50, 5 << 2, 1])) }   // promises 50 bytes, gives too few
        #expect(throws: SlimError.damaged) { try IWAPatcher(Data([0, 4, 0, 0, 8, 0 << 2, 65, UInt8((8 - 4) << 2 | 1)])) } // copy cut off
    }
}

/// A stand-in for a Keynote file: real media, a real checksum list, dummy document data.
final class KeynoteFixture {
    let t = TempDir("key")
    let form: KeynoteForm
    let input: URL
    /// Entry names in the order Keynote writes them.
    let names = ["Data/a-1.jpg", "Data/a-small-2.jpg", "Data/b-3.tif", "Data/c-4.png", "Data/Hu2", "Data/lean-6.jpg", "Data/stray-7.png",
                 "Index/Document.iwa", "Index/Metadata.iwa", "Metadata/x.plist", "preview.jpg"]
    let source: URL
    var digests: [String: Data] = [:]

    init(_ form: KeynoteForm, protected: Bool = false) {
        self.form = form
        source = t.sub("source")
        let fm = FileManager.default
        for d in ["Data", "Index", "Metadata"] { try! fm.createDirectory(at: source.appendingPathComponent(d), withIntermediateDirectories: true) }
        let data = source.appendingPathComponent("Data")
        Pictures.write([Pictures.image(.photo, 4000, 3000)], .jpeg, to: data.appendingPathComponent("a-1.jpg"), properties: [kCGImageDestinationLossyCompressionQuality: 0.97])
        Pictures.write([Pictures.image(.photo, 256, 192)], .jpeg, to: data.appendingPathComponent("a-small-2.jpg"), properties: [kCGImageDestinationLossyCompressionQuality: 0.97])
        Pictures.write([Pictures.image(.photo, 1000, 800)], .tiff, to: data.appendingPathComponent("b-3.tif"), properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]])
        Pictures.write([Pictures.sixteenBit(Pictures.image(.photo, 700, 500))], .png, to: data.appendingPathComponent("c-4.png"))
        Movies.make(data.appendingPathComponent("Hu2.mov"), seconds: 1, size: "320x240", video: ["-c:v", "prores_ks", "-profile:v", "2"])
        try! fm.moveItem(at: data.appendingPathComponent("Hu2.mov"), to: data.appendingPathComponent("Hu2"))
        Pictures.write([Pictures.image(.photo, 500, 400)], .jpeg, to: data.appendingPathComponent("lean-6.jpg"), properties: [kCGImageDestinationLossyCompressionQuality: 0.6])
        // A heavy picture the checksum list does not mention: it must be left alone.
        Pictures.write([Pictures.sixteenBit(Pictures.image(.photo, 600, 600))], .png, to: data.appendingPathComponent("stray-7.png"))
        try! Data((0..<3000).map { UInt8(truncatingIfNeeded: $0 &* 11) }).write(to: source.appendingPathComponent("Index/Document.iwa"))
        try! Data("<plist><dict/></plist>".utf8).write(to: source.appendingPathComponent("Metadata/x.plist"))
        Pictures.write([Pictures.image(.flat, 64, 48)], .jpeg, to: source.appendingPathComponent("preview.jpg"))
        if protected { try! Data([1, 2, 3]).write(to: source.appendingPathComponent(".iwpv2")) }

        var raw: [UInt8] = Array(repeating: 0x0A, count: 80)
        for n in names where n.hasPrefix("Data/") && n != "Data/stray-7.png" {
            let d = sha1(try! Data(contentsOf: source.appendingPathComponent(n)))
            digests[n] = d
            raw += [0x1A, 20] + [UInt8](d) + Array((n as NSString).lastPathComponent.utf8) + [0x22, 0x00]
        }
        try! Data(iwaChunk(raw)).write(to: source.appendingPathComponent("Index/Metadata.iwa"))

        var all = names
        if protected { all.append(".iwpv2") }
        switch form {
        case .singleFile:
            input = t.url.appendingPathComponent("Mein Vortrag.key")
            try! ZipArchive.create(from: source, entries: all.map { ZipEntry(name: $0, stored: true, size: 0, dosTime: 0x6000, dosDate: 0x5821, madeBy: 62) }, to: input)
        case .folder:
            input = t.url.appendingPathComponent("Mein Vortrag.key")
            try! fm.createDirectory(at: input, withIntermediateDirectories: true)
            for top in ["Data", "Metadata", "preview.jpg"] + (protected ? [".iwpv2"] : []) { try! fm.copyItem(at: source.appendingPathComponent(top), to: input.appendingPathComponent(top)) }
            try! ZipArchive.create(from: source, entries: ["Index/Document.iwa", "Index/Metadata.iwa"].map { ZipEntry(name: $0, stored: true, size: 0, madeBy: 62) },
                                   to: input.appendingPathComponent("Index.zip"))
        }
    }
}

/// Each form is shrunk once and shared by the tests.
final class ShrunkKeynote: @unchecked Sendable {
    static let single = ShrunkKeynote(.singleFile)
    static let folder = ShrunkKeynote(.folder)
    let fixture: KeynoteFixture
    let output: URL, unpacked: URL
    let report: Report
    let inputBefore: [String: Data]

    init(_ form: KeynoteForm) {
        fixture = KeynoteFixture(form)
        inputBefore = Self.snapshot(fixture.input)
        output = fixture.t.url.appendingPathComponent("out.key")
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: fixture.t.sub("work"))
        report = try! KeynoteHandler.shrink(input: fixture.input, output: output, context: context)
        unpacked = fixture.t.sub("unpacked")
        if form == .singleFile { try! ZipArchive.extract(output, to: unpacked) }
        else {
            for item in try! FileManager.default.contentsOfDirectory(atPath: output.path) where item != "Index.zip" {
                try! FileManager.default.copyItem(at: output.appendingPathComponent(item), to: unpacked.appendingPathComponent(item))
            }
            try! ZipArchive.extract(output.appendingPathComponent("Index.zip"), to: unpacked)
        }
    }
    func data(_ name: String) -> Data { (try? Data(contentsOf: unpacked.appendingPathComponent(name))) ?? Data() }
    func original(_ name: String) -> Data { try! Data(contentsOf: fixture.source.appendingPathComponent(name)) }

    /// Every file under a path (or the single file itself) with its bytes.
    static func snapshot(_ url: URL) -> [String: Data] {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        guard isDir.boolValue else { return ["": try! Data(contentsOf: url)] }
        var out: [String: Data] = [:]
        for case let f as String in FileManager.default.enumerator(atPath: url.path)! {
            var d: ObjCBool = false
            FileManager.default.fileExists(atPath: url.appendingPathComponent(f).path, isDirectory: &d)
            if !d.boolValue { out[f] = try! Data(contentsOf: url.appendingPathComponent(f)) }
        }
        return out
    }
}

@Suite struct KeynoteHandlerTests {
    static let both = [ShrunkKeynote.single, ShrunkKeynote.folder]

    @Test func testNameListOrderAndMethodsIdentical() throws {
        let k = ShrunkKeynote.single
        let before = try ZipArchive.list(k.fixture.input), after = try ZipArchive.list(k.output)
        #expect(after.map(\.name) == before.map(\.name))
        #expect(after.map(\.stored) == before.map(\.stored))
        #expect(after.map(\.dosDate) == before.map(\.dosDate) && after.map(\.madeBy) == before.map(\.madeBy))
        #expect(try ZipArchive.records(k.output).allSatisfy { $0.extraLength == 0 && $0.flags == 0 })
    }

    @Test func testFolderFormProducesFolder() throws {
        let k = ShrunkKeynote.folder
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: k.output.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(Set(ShrunkKeynote.snapshot(k.output).keys) == Set(k.inputBefore.keys))
        #expect(try ZipArchive.list(k.output.appendingPathComponent("Index.zip")).map(\.name) == ["Index/Document.iwa", "Index/Metadata.iwa"])
        #expect(try ZipArchive.list(k.output.appendingPathComponent("Index.zip")).allSatisfy(\.stored))
    }

    @Test(arguments: both) func testIndexAndMetadataBytesIdentical(_ k: ShrunkKeynote) {
        for name in ["Index/Document.iwa", "Metadata/x.plist", "preview.jpg"] { #expect(k.data(name) == k.original(name), "\(name)") }
    }

    @Test(arguments: both) func testSmallThumbnailsUntouched(_ k: ShrunkKeynote) {
        #expect(k.data("Data/a-small-2.jpg") == k.original("Data/a-small-2.jpg"))
    }

    @Test(arguments: both) func testJPEGIsCappedToTheLongEdge(_ k: ShrunkKeynote) throws {
        let back = try #require(Pictures.read(k.data("Data/a-1.jpg")))
        #expect(back.image.width == 2880 && back.image.height == 2160)
        #expect(k.data("Data/a-1.jpg").count < k.original("Data/a-1.jpg").count)
    }

    @Test(arguments: both) func testTIFFStillTIFFAndSmaller(_ k: ShrunkKeynote) throws {
        let d = k.data("Data/b-3.tif")
        #expect(MediaSniffer.type(ofHeader: [UInt8](d.prefix(32))) == .tiff)
        #expect(d.count < k.original("Data/b-3.tif").count)
        let back = try #require(Pictures.read(d))
        #expect(back.image.width == 1000)
    }

    @Test(arguments: both) func testPNGStillPNG(_ k: ShrunkKeynote) throws {
        let d = k.data("Data/c-4.png")
        #expect(MediaSniffer.type(ofHeader: [UInt8](d.prefix(32))) == .png)
        #expect(d.count < k.original("Data/c-4.png").count)
    }

    @Test(arguments: both) func testExtensionlessMovieIsH264UnderSameName(_ k: ShrunkKeynote) throws {
        let p = try MovieShrinker.probe(k.unpacked.appendingPathComponent("Data/Hu2"), tools: Movies.tools)
        #expect(p.codec == "h264")
        let brand = k.data("Data/Hu2").prefix(12).suffix(4)
        #expect(String(decoding: brand, as: UTF8.self) == "qt  ")
        #expect(k.data("Data/Hu2").count < k.original("Data/Hu2").count)
    }

    @Test(arguments: both) func testOutputSmaller(_ k: ShrunkKeynote) {
        let before = k.inputBefore.values.reduce(0) { $0 + $1.count }, after = ShrunkKeynote.snapshot(k.output).values.reduce(0) { $0 + $1.count }
        #expect(after < before * 8 / 10)
    }

    @Test(arguments: both) func testChecksumPatchedForEveryReplacedFile(_ k: ShrunkKeynote) throws {
        let list = try IWAPatcher(k.data("Index/Metadata.iwa"))
        for name in ["Data/a-1.jpg", "Data/b-3.tif", "Data/c-4.png", "Data/Hu2"] {
            #expect(list.count(of: sha1(k.data(name))) == 1, "new checksum of \(name)")
            #expect(list.count(of: try #require(k.fixture.digests[name])) == 0, "old checksum of \(name)")
        }
        for name in ["Data/a-small-2.jpg", "Data/lean-6.jpg"] {
            #expect(list.count(of: try #require(k.fixture.digests[name])) == 1, "\(name) was not replaced")
        }
        #expect(list.raw.count == (try IWAPatcher(k.original("Index/Metadata.iwa"))).raw.count)
    }

    @Test(arguments: both) func testPictureMissingFromTheChecksumListIsLeftAlone(_ k: ShrunkKeynote) {
        #expect(k.data("Data/stray-7.png") == k.original("Data/stray-7.png"))
        #expect(k.report.items.first { $0.name == "stray-7.png" }?.action == .kept(reason: "not in the file's own list"))
    }

    @Test(arguments: both) func testOriginalIsNotChanged(_ k: ShrunkKeynote) {
        #expect(ShrunkKeynote.snapshot(k.fixture.input) == k.inputBefore)
    }

    @Test(arguments: both) func testReport(_ k: ShrunkKeynote) {
        let by = Dictionary(uniqueKeysWithValues: k.report.items.map { ($0.name, $0) })
        #expect(by["a-1.jpg"]?.action == .shrunk && by["Hu2"]?.kind == .movie && by["Hu2"]?.action == .shrunk)
        #expect(by["lean-6.jpg"]?.action == .kept(reason: "no safe gain"))
        #expect(by["a-small-2.jpg"] == nil)
    }

    @Test(arguments: [KeynoteForm.singleFile, .folder]) func testCancelThrowsAndLeavesNothing(_ form: KeynoteForm) {
        let f = KeynoteFixture(form)
        let out = f.t.url.appendingPathComponent("out.key")
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: f.t.sub("work"), isCancelled: { true })
        #expect(throws: SlimError.cancelled) { try KeynoteHandler.shrink(input: f.input, output: out, context: context) }
        #expect(!exists(out))
    }

    // Review Focus 3
    @Test(arguments: [KeynoteForm.singleFile, .folder]) func testPasswordProtectedDeckIsNamedAsSuch(_ form: KeynoteForm) {
        let f = KeynoteFixture(form, protected: true)
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: f.t.sub("work"))
        #expect(throws: SlimError.passwordProtected) { try KeynoteHandler.shrink(input: f.input, output: f.t.url.appendingPathComponent("o.key"), context: context) }
    }

    @Test func testOldAndBrokenFilesAreNamedAsSuch() throws {
        let t = TempDir()
        let context = HandlerContext(level: .balanced, tools: Movies.tools, workFolder: t.sub("work"))
        // Keynote '09 kept its document in index.apxl.
        let src = t.sub("src"); try Data("<x/>".utf8).write(to: src.appendingPathComponent("index.apxl"))
        let old = t.url.appendingPathComponent("old.key")
        try ZipArchive.create(from: src, entries: [ZipEntry(name: "index.apxl", stored: true, size: 0)], to: old)
        #expect(throws: SlimError.oldKeynote) { try KeynoteHandler.shrink(input: old, output: t.url.appendingPathComponent("a.key"), context: context) }
        let oldFolder = t.sub("oldfolder.key"); try Data("<x/>".utf8).write(to: oldFolder.appendingPathComponent("index.apxl.gz"))
        #expect(throws: SlimError.oldKeynote) { try KeynoteHandler.shrink(input: oldFolder, output: t.url.appendingPathComponent("b.key"), context: context) }
        let junk = t.file("junk.key", Array("this is not a keynote file, only some text of fair length".utf8))
        #expect(throws: SlimError.damaged) { try KeynoteHandler.shrink(input: junk, output: t.url.appendingPathComponent("c.key"), context: context) }
        let emptyFolder = t.sub("empty.key")
        #expect(throws: SlimError.damaged) { try KeynoteHandler.shrink(input: emptyFolder, output: t.url.appendingPathComponent("d.key"), context: context) }
        for n in ["a.key", "b.key", "c.key", "d.key"] { #expect(!exists(t.url.appendingPathComponent(n))) }
    }

    @Test func testContainerIsReadFromTheFileNotTheName() throws {
        let t = TempDir()
        let mov = Movies.make(t.url.appendingPathComponent("a.mov"), seconds: 1, size: "160x120", video: ["-c:v", "mpeg4"])
        let mp4 = Movies.make(t.url.appendingPathComponent("b.mp4"), seconds: 1, size: "160x120", video: ["-c:v", "mpeg4"])
        let avi = Movies.make(t.url.appendingPathComponent("c.avi"), seconds: 1, size: "160x120", video: ["-c:v", "mpeg4"])
        let m4v = t.file("d", [0, 0, 0, 24] + Array("ftypM4V ".utf8) + [0, 0, 0, 0])
        #expect(KeynoteHandler.container(of: mov) == "mov")
        #expect(KeynoteHandler.container(of: mp4) == "mp4")
        #expect(KeynoteHandler.container(of: avi) == nil)
        #expect(KeynoteHandler.container(of: m4v) == "m4v")
        #expect(KeynoteHandler.container(of: t.file("old", [0, 0, 0, 8] + Array("wide".utf8) + [0, 0, 0, 0] + Array("mdat".utf8))) == "mov")
    }
}

extension ShrunkKeynote: CustomTestStringConvertible {
    var testDescription: String { fixture.form == .singleFile ? "single file" : "folder" }
}

@Suite struct KeynoteFolderCopyTests {
    let t = TempDir("keycopy")

    @Test func testFolderDeckIsCopiedFileByFileAndStopsBetweenFiles() {
        let k = KeynoteFixture(.folder)
        let stop = Locked(false), copied = Locked(0)
        #expect(throws: SlimError.cancelled) {
            _ = try KeynotePackage(input: k.input, workFolder: t.sub("w"), isCancelled: { stop.value }, copy: { from, to in
                try FileManager.default.copyItem(at: from, to: to)
                copied.update { $0 += 1 }
                stop.update { $0 = true }
            })
        }
        #expect(copied.value == 1)
    }

    @Test func testStopDuringABigFileOfAFolderDeckEndsAtOnce() {
        let k = KeynoteFixture(.folder)
        let stop = Locked(false)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let start = Date()
        #expect(throws: SlimError.cancelled) {
            _ = try KeynotePackage(input: k.input, workFolder: t.sub("w"), isCancelled: { stop.value }, copy: { _, _ in
                stop.update { $0 = true }
                gate.wait()                                 // a copy that does not come back
            })
        }
        #expect(Date().timeIntervalSince(start) < 10)      // the gate is still shut: coming back at all is the proof
    }

    @Test func testFolderDeckCopyKeepsEverythingTheOldCopyKept() throws {
        let k = KeynoteFixture(.folder)
        let fm = FileManager.default
        try fm.createDirectory(at: k.input.appendingPathComponent("Metadata/empty"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: k.input.appendingPathComponent("Metadata/link").path, withDestinationPath: "x.plist")
        try Data([9]).write(to: k.input.appendingPathComponent("Metadata/.hidden"))
        let tag = "com.apple.metadata:_kMDItemUserTags", value: [UInt8] = [1, 2, 3, 4]
        #expect(setxattr(k.input.path, tag, value, value.count, 0, 0) == 0)

        let package = try KeynotePackage(input: k.input, workFolder: t.sub("w"))
        var isFolder: ObjCBool = false
        #expect(fm.fileExists(atPath: package.root.appendingPathComponent("Metadata/empty").path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(try fm.destinationOfSymbolicLink(atPath: package.root.appendingPathComponent("Metadata/link").path) == "x.plist")
        #expect(try Data(contentsOf: package.root.appendingPathComponent("Metadata/.hidden")) == Data([9]))
        var read = [UInt8](repeating: 0, count: 16)
        let n = getxattr(package.root.path, tag, &read, read.count, 0, 0)
        #expect(n == 4 && Array(read.prefix(4)) == value)
        #expect(KeynotePackage.files(under: package.root) == KeynotePackage.files(under: k.input))
        for path in KeynotePackage.files(under: k.input) where !path.hasSuffix("link") {
            #expect(try Data(contentsOf: package.root.appendingPathComponent(path)) == Data(contentsOf: k.input.appendingPathComponent(path)), "\(path)")
        }
    }
}
