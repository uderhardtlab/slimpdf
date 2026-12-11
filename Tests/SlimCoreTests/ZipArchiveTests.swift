import Foundation
import Testing
@testable import SlimCore

@Suite struct ZipArchiveTests {
    let t = TempDir()
    private func sh(_ cmd: String, in dir: URL) -> Int32 {
        (try? ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", cmd], currentDirectory: dir).status) ?? -1
    }
    private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
    private func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }

    /// A valid one-entry stored zip, built by hand so the name and checksum can be anything.
    private func tinyZip(name: String, data: [UInt8], crc: Int? = nil) -> [UInt8] {
        let n = Array(name.utf8)
        let c = crc ?? Int(ZipArchive.crc32(Data(data)))
        let local = le32(0x04034b50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21) + le32(c) + le32(data.count) + le32(data.count) + le16(n.count) + le16(0) + n
        let central = le32(0x02014b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21) + le32(c) + le32(data.count) + le32(data.count)
            + le16(n.count) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0) + n
        let end = le32(0x06054b50) + le16(0) + le16(0) + le16(1) + le16(1) + le32(central.count) + le32(local.count + data.count) + le16(0)
        return local + data + central + end
    }

    /// b.txt deflated first, then a.bin stored: order and method both differ from the alphabet and from one default.
    private func mixedZip() -> URL {
        let src = t.sub("src")
        try! Data(String(repeating: "hello slim ", count: 400).utf8).write(to: src.appendingPathComponent("b.txt"))
        try! Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: src.appendingPathComponent("a.bin"))
        #expect(sh("/usr/bin/zip -q -X -D ../mixed.zip b.txt && /usr/bin/zip -q -X -D -0 ../mixed.zip a.bin", in: src) == 0)
        return t.url.appendingPathComponent("mixed.zip")
    }

    @Test func testListKeepsOrderAndMethod() throws {
        let entries = try ZipArchive.list(mixedZip())
        #expect(entries.map(\.name) == ["b.txt", "a.bin"])
        #expect(entries.map(\.stored) == [false, true])
        #expect(entries.map(\.size) == [4400, 5000])
    }

    @Test func testExtractGivesBackTheBytes() throws {
        let out = t.sub("out")
        try ZipArchive.extract(mixedZip(), to: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("b.txt")) == Data(String(repeating: "hello slim ", count: 400).utf8))
        #expect(try Data(contentsOf: out.appendingPathComponent("a.bin")) == Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) }))
    }

    @Test func testRoundTripMirrorsOrderAndMethod() throws {
        let zip = mixedZip(), out = t.sub("out"), again = t.url.appendingPathComponent("again.zip")
        let entries = try ZipArchive.list(zip)
        try ZipArchive.extract(zip, to: out)
        try ZipArchive.create(from: out, entries: entries, to: again)
        #expect(try ZipArchive.list(again) == entries)
        #expect(sh("/usr/bin/unzip -tqq again.zip", in: t.url) == 0)
        #expect(try ZipArchive.records(again).allSatisfy { $0.extraLength == 0 && $0.flags == 0 })
        let check = t.sub("check")
        #expect(sh("/usr/bin/unzip -qq again.zip -d check", in: t.url) == 0)
        #expect(try Data(contentsOf: check.appendingPathComponent("b.txt")) == Data(contentsOf: out.appendingPathComponent("b.txt")))
        #expect(try Data(contentsOf: check.appendingPathComponent("a.bin")) == Data(contentsOf: out.appendingPathComponent("a.bin")))
    }

    @Test func testCreateFollowsTheGivenOrderAndMethodNotTheFolder() throws {
        let src = t.sub("src")
        for n in ["one.txt", "two.txt", "three.txt"] { try Data(String(repeating: n, count: 300).utf8).write(to: src.appendingPathComponent(n)) }
        let wanted = [ZipEntry(name: "two.txt", stored: true, size: 0), ZipEntry(name: "three.txt", stored: false, size: 0), ZipEntry(name: "one.txt", stored: true, size: 0)]
        let zip = t.url.appendingPathComponent("o.zip")
        try ZipArchive.create(from: src, entries: wanted, to: zip)
        let got = try ZipArchive.list(zip)
        #expect(got.map(\.name) == ["two.txt", "three.txt", "one.txt"])
        #expect(got.map(\.stored) == [true, false, true])
        #expect(got.map(\.size) == [2100, 2700, 2100])
        #expect(size(zip) < 2100 + 2700 + 2100 + 400)
    }

    @Test func testUnicodeAndSpaceNames() throws {
        let src = t.sub("src")
        let names = ["Data/Über sicht 1.png", "Data/日本 語.txt", "Index/Plain File.iwa"]
        for n in names {
            let u = src.appendingPathComponent(n)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(n.utf8).write(to: u)
        }
        let zip = t.url.appendingPathComponent("u.zip")
        try ZipArchive.create(from: src, entries: names.map { ZipEntry(name: $0, stored: true, size: 0) }, to: zip)
        #expect(try ZipArchive.list(zip).map(\.name) == names)
        #expect(sh("/usr/bin/unzip -tqq u.zip", in: t.url) == 0)
        let out = t.sub("out")
        try ZipArchive.extract(zip, to: out)
        for n in names { #expect(try Data(contentsOf: out.appendingPathComponent(n)) == Data(n.utf8)) }
    }

    @Test func testDatesSurviveARoundTrip() throws {
        let zip = mixedZip(), out = t.sub("out"), again = t.url.appendingPathComponent("again.zip")
        let entries = try ZipArchive.list(zip)
        #expect(entries.allSatisfy { $0.dosDate > 0x21 })
        try ZipArchive.extract(zip, to: out)
        try ZipArchive.create(from: out, entries: entries, to: again)
        #expect(try ZipArchive.list(again).map(\.dosDate) == entries.map(\.dosDate))
        #expect(try ZipArchive.list(again).map(\.dosTime) == entries.map(\.dosTime))
    }

    @Test func testEmptyFileAndEmptyArchive() throws {
        let src = t.sub("src")
        try Data().write(to: src.appendingPathComponent("empty.bin"))
        let zip = t.url.appendingPathComponent("e.zip")
        try ZipArchive.create(from: src, entries: [ZipEntry(name: "empty.bin", stored: false, size: 0)], to: zip)
        #expect(try ZipArchive.list(zip).map(\.size) == [0])
        #expect(sh("/usr/bin/unzip -tqq e.zip", in: t.url) == 0)
        let none = t.url.appendingPathComponent("none.zip")
        try ZipArchive.create(from: src, entries: [], to: none)
        #expect(try ZipArchive.list(none).isEmpty)
        let out = t.sub("out")
        try ZipArchive.extract(zip, to: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("empty.bin")).isEmpty)
    }

    @Test func testZip64StructuresAreWrittenAndReadBack() throws {
        let src = t.sub("src")
        let big = Data((0..<70_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
        try big.write(to: src.appendingPathComponent("big.bin"))
        try Data("x".utf8).write(to: src.appendingPathComponent("small.txt"))
        let zip = t.url.appendingPathComponent("z64.zip")
        let wanted = [ZipEntry(name: "big.bin", stored: true, size: 0), ZipEntry(name: "small.txt", stored: false, size: 0)]
        // Pretend that 4 GB is 50 000 bytes, so the 64-bit records are used without a huge file.
        try ZipArchive.create(from: src, entries: wanted, to: zip, zip64Above: 50_000)
        #expect(try ZipArchive.records(zip).first?.extraLength ?? 0 > 0)
        #expect(try ZipArchive.list(zip).map(\.size) == [70_000, 1])
        #expect(sh("/usr/bin/unzip -tqq z64.zip", in: t.url) == 0)
        let out = t.sub("out")
        try ZipArchive.extract(zip, to: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("big.bin")) == big)
        #expect(try Data(contentsOf: out.appendingPathComponent("small.txt")) == Data("x".utf8))
    }

    @Test func testNotAZipThrowsDamaged() {
        let f = t.file("plain.pptx", Array("this is just text, long enough to hold an end record, but it has none".utf8))
        #expect(throws: SlimError.damaged) { try ZipArchive.list(f) }
        #expect(throws: SlimError.damaged) { try ZipArchive.list(t.file("empty.key", [])) }
        #expect(throws: SlimError.damaged) { try ZipArchive.list(t.url.appendingPathComponent("missing.key")) }
    }

    @Test func testTruncatedZipThrowsDamaged() throws {
        let whole = try Data(contentsOf: mixedZip())
        let cut = t.file("cut.zip", whole.prefix(whole.count / 2))
        #expect(throws: SlimError.damaged) { try ZipArchive.list(cut) }
        // The directory is intact but the data it points at is gone.
        let hollow = t.file("hollow.zip", whole.suffix(whole.count - 3000))
        #expect(throws: SlimError.damaged) {
            _ = try ZipArchive.list(hollow)
            try ZipArchive.extract(hollow, to: t.sub("x"))
        }
    }

    @Test func testOLEFileThrowsDamaged() {
        let f = t.file("locked.pptx", [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + [UInt8](repeating: 0, count: 600))
        #expect(throws: SlimError.damaged) { try ZipArchive.list(f) }
    }

    @Test func testWrongChecksumThrowsDamaged() {
        let good = t.file("good.zip", tinyZip(name: "a.txt", data: Array("payload".utf8)))
        #expect(throws: Never.self) { try ZipArchive.extract(good, to: t.sub("g")) }
        let bad = t.file("bad.zip", tinyZip(name: "a.txt", data: Array("payload".utf8), crc: 12345))
        #expect(throws: SlimError.damaged) { try ZipArchive.extract(bad, to: t.sub("b")) }
    }

    @Test func testVerifyPassesGoodAndFailsBad() throws {
        #expect(throws: Never.self) { try ZipArchive.verify(mixedZip()) }
        let bad = t.file("bad.zip", tinyZip(name: "a.txt", data: Array("payload".utf8), crc: 12345))
        #expect(throws: SlimError.damaged) { try ZipArchive.verify(bad) }
        var bytes = [UInt8](try Data(contentsOf: mixedZip()))
        bytes[40] ^= 0xFF                      // inside the first entry's compressed data
        #expect(throws: SlimError.damaged) { try ZipArchive.verify(t.file("flipped.zip", bytes)) }
    }

    @Test func testNamesThatEscapeTheFolderAreRefused() {
        for name in ["../evil.txt", "/abs/evil.txt", "a/../../evil.txt"] {
            let zip = t.file("slip-\(abs(name.hashValue)).zip", tinyZip(name: name, data: [1, 2, 3]))
            let dest = t.sub("dest-\(abs(name.hashValue))")
            #expect(throws: SlimError.damaged) { try ZipArchive.extract(zip, to: dest) }
            #expect(!exists(t.url.appendingPathComponent("evil.txt")))
        }
    }

    @Test func testMissingSourceFileThrows() {
        #expect(throws: SlimError.self) {
            try ZipArchive.create(from: t.sub("src"), entries: [ZipEntry(name: "nope.txt", stored: true, size: 0)], to: t.url.appendingPathComponent("x.zip"))
        }
        #expect(!exists(t.url.appendingPathComponent("x.zip")))
    }
}
