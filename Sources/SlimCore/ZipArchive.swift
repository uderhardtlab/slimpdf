import Foundation
import zlib

/// One file inside a zip, as callers see it.
public struct ZipEntry: Sendable, Equatable {
    public var name: String
    /// True when the bytes are kept as they are (no compression).
    public var stored: Bool
    /// Uncompressed size. Ignored by `create`, which reads the real file.
    public var size: Int64
    /// Modification time and date in the zip's own (MS-DOS) format. The default is 1 January 1980.
    public var dosTime: UInt16
    public var dosDate: UInt16
    /// The "version made by" number the writing program put in. Keynote writes 62. Kept so an unchanged
    /// Keynote file comes back byte for byte.
    public var madeBy: UInt16
    /// File attributes as the writing system recorded them (Unix permissions when the zip came from a Unix tool).
    /// They belong with `madeBy`: one without the other makes unzip create unreadable files.
    public var externalAttributes: UInt32

    public init(name: String, stored: Bool, size: Int64, dosTime: UInt16 = 0, dosDate: UInt16 = 0x21, madeBy: UInt16 = 20,
                externalAttributes: UInt32 = 0) {
        self.name = name; self.stored = stored; self.size = size; self.dosTime = dosTime; self.dosDate = dosDate
        self.madeBy = madeBy; self.externalAttributes = externalAttributes
    }
}

/// A zip reader and writer that keeps what Keynote and PowerPoint care about: entry order,
/// stored or deflated per entry, dates, and no extra fields.
public enum ZipArchive {
    /// One record of the zip's table of contents.
    struct Record {
        var name: String
        var flags: UInt16
        var method: UInt16
        var time: UInt16
        var date: UInt16
        var crc: UInt32
        var compressedSize: UInt64
        var size: UInt64
        var localOffset: UInt64
        var extraLength: Int
        var madeBy: UInt16
        var externalAttributes: UInt32
    }

    private static let chunk = 1 << 20

    // MARK: Reading

    /// Entries in the order of the zip's table of contents.
    public static func list(_ url: URL) throws -> [ZipEntry] {
        try records(url).map {
            ZipEntry(name: $0.name, stored: $0.method == 0, size: Int64(clamping: $0.size), dosTime: $0.time, dosDate: $0.date, madeBy: $0.madeBy,
                     externalAttributes: $0.externalAttributes)
        }
    }

    static func records(_ url: URL) throws -> [Record] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw SlimError.damaged }
        defer { try? handle.close() }
        return try records(handle)
    }

    private static func records(_ handle: FileHandle) throws -> [Record] {
        guard let fileSize = try? handle.seekToEnd(), fileSize >= 22 else { throw SlimError.damaged }
        let tailLength = min(fileSize, 65_557)
        let tailStart = fileSize - tailLength
        let tail = try read(handle, at: tailStart, count: Int(tailLength))

        // The end record is the last one whose comment length fits exactly.
        var end = -1
        var i = tail.count - 22
        while i >= 0 {
            if tail[i] == 0x50, tail[i + 1] == 0x4b, tail[i + 2] == 0x05, tail[i + 3] == 0x06,
               i + 22 + Int(le16(tail, i + 20)) == tail.count { end = i; break }
            i -= 1
        }
        guard end >= 0 else { throw SlimError.damaged }
        var count = UInt64(le16(tail, end + 10))
        var dirSize = UInt64(le32(tail, end + 12))
        var dirOffset = UInt64(le32(tail, end + 16))

        if count == 0xFFFF || dirSize == 0xFFFF_FFFF || dirOffset == 0xFFFF_FFFF {
            // 64-bit form: a locator sits right before the end record.
            guard end >= 20, le32(tail, end - 20) == 0x07064b50 else { throw SlimError.damaged }
            let at = le64(tail, end - 20 + 8)
            guard at <= fileSize, fileSize - at >= 56 else { throw SlimError.damaged }
            let big = try read(handle, at: at, count: 56)
            guard le32(big, 0) == 0x06064b50 else { throw SlimError.damaged }
            count = le64(big, 32); dirSize = le64(big, 40); dirOffset = le64(big, 48)
        }
        guard dirOffset <= fileSize, dirSize <= fileSize - dirOffset, count <= dirSize / 46 else { throw SlimError.damaged }
        let dir = try read(handle, at: dirOffset, count: Int(dirSize))

        var out: [Record] = []
        out.reserveCapacity(Int(count))
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= dir.count, le32(dir, p) == 0x02014b50 else { throw SlimError.damaged }
            let flags = le16(dir, p + 8), method = le16(dir, p + 10)
            let nameLength = Int(le16(dir, p + 28)), extraLength = Int(le16(dir, p + 30)), commentLength = Int(le16(dir, p + 32))
            guard p + 46 + nameLength + extraLength + commentLength <= dir.count else { throw SlimError.damaged }
            var compressed = UInt64(le32(dir, p + 20)), size = UInt64(le32(dir, p + 24)), offset = UInt64(le32(dir, p + 42))
            let nameBytes = Data(dir[(p + 46)..<(p + 46 + nameLength)])

            // 64-bit sizes live in extra field 0x0001, only for the values that did not fit.
            var e = p + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = le16(dir, e), length = Int(le16(dir, e + 2))
                guard e + 4 + length <= extraEnd else { throw SlimError.damaged }
                if id == 0x0001 {
                    var q = e + 4
                    func next() throws -> UInt64 {
                        guard q + 8 <= e + 4 + length else { throw SlimError.damaged }
                        defer { q += 8 }
                        return le64(dir, q)
                    }
                    if size == 0xFFFF_FFFF { size = try next() }
                    if compressed == 0xFFFF_FFFF { compressed = try next() }
                    if offset == 0xFFFF_FFFF { offset = try next() }
                }
                e += 4 + length
            }
            if flags & 1 != 0 { throw SlimError.passwordProtected }
            guard method == 0 || method == 8 else { throw SlimError.damaged }
            guard offset <= fileSize, fileSize - offset >= 30, compressed <= fileSize - offset else { throw SlimError.damaged }
            guard let name = String(data: nameBytes, encoding: .utf8) ?? String(data: nameBytes, encoding: cp437), !name.isEmpty else {
                throw SlimError.damaged
            }
            out.append(Record(name: name, flags: flags, method: method, time: le16(dir, p + 12), date: le16(dir, p + 14),
                              crc: le32(dir, p + 16), compressedSize: compressed, size: size, localOffset: offset, extraLength: extraLength,
                              madeBy: le16(dir, p + 4), externalAttributes: le32(dir, p + 38)))
            p += 46 + nameLength + extraLength + commentLength
        }
        return out
    }

    /// Unpacks every entry into `folder` and checks each checksum. Throws `SlimError.damaged` on any mismatch,
    /// and for entry names that would land outside `folder`.
    public static func extract(_ url: URL, to folder: URL, isCancelled: @Sendable () -> Bool = { false }) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw SlimError.damaged }
        defer { try? handle.close() }
        let all = try records(handle)
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let fm = FileManager.default
        for r in all {
            if isCancelled() { throw SlimError.cancelled }
            let parts = r.name.split(separator: "/", omittingEmptySubsequences: true)
            guard !r.name.hasPrefix("/"), !r.name.contains("\0"), !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else {
                throw SlimError.damaged
            }
            let dest = folder.appendingPathComponent(r.name)
            if r.name.hasSuffix("/") {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

            guard fm.createFile(atPath: dest.path, contents: nil), let out = try? FileHandle(forWritingTo: dest) else {
                throw SlimError.cannotWrite(folder: folder)
            }
            defer { try? out.close() }
            try stream(handle, r, fileSize: fileSize) { try out.write(contentsOf: $0) }
        }
    }

    /// Reads every entry and checks its checksum, like `unzip -t`. Throws `SlimError.damaged` on the first problem.
    public static func verify(_ url: URL, isCancelled: @Sendable () -> Bool = { false }) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw SlimError.damaged }
        defer { try? handle.close() }
        let all = try records(handle)
        let fileSize = (try? handle.seekToEnd()) ?? 0
        for r in all where !r.name.hasSuffix("/") {
            if isCancelled() { throw SlimError.cancelled }
            try stream(handle, r, fileSize: fileSize) { _ in }
        }
    }

    /// Hands the uncompressed bytes of one entry to `sink`, then checks size and checksum.
    private static func stream(_ handle: FileHandle, _ r: Record, fileSize: UInt64, sink: (Data) throws -> Void) throws {
        let local = try read(handle, at: r.localOffset, count: 30)
        guard le32(local, 0) == 0x04034b50 else { throw SlimError.damaged }
        let dataStart = r.localOffset + 30 + UInt64(le16(local, 26)) + UInt64(le16(local, 28))
        guard dataStart <= fileSize, r.compressedSize <= fileSize - dataStart else { throw SlimError.damaged }
        try handle.seek(toOffset: dataStart)
        var crc: UInt = 0
        var written: UInt64 = 0
        var remaining = r.compressedSize
        if r.method == 0 {
            while remaining > 0 {
                let piece = try readPiece(handle, min(UInt64(chunk), remaining))
                remaining -= UInt64(piece.count)
                crc = update(crc, piece); written += UInt64(piece.count)
                try sink(piece)
            }
        } else {
            let inflater = try Zlib(inflate: true)
            var finished = false
            while remaining > 0, !finished {
                let piece = try readPiece(handle, min(UInt64(chunk), remaining))
                remaining -= UInt64(piece.count)
                finished = try inflater.run(piece, finish: remaining == 0) { produced in
                    crc = update(crc, produced); written += UInt64(produced.count)
                    try sink(produced)
                }
            }
            inflater.end()
            guard finished else { throw SlimError.damaged }
        }
        guard UInt32(truncatingIfNeeded: crc) == r.crc, written == r.size else { throw SlimError.damaged }
    }

    // MARK: Writing

    /// Writes `entries` in the given order, each stored or deflated as flagged, reading the bytes from `folder`.
    /// No extra fields are written, except the 64-bit size field where a file or the archive passes 4 GB.
    public static func create(from folder: URL, entries: [ZipEntry], to url: URL, isCancelled: @Sendable () -> Bool = { false }) throws {
        try create(from: folder, entries: entries, to: url, zip64Above: 0xFFFF_FFFF, isCancelled: isCancelled)
    }

    static func create(from folder: URL, entries: [ZipEntry], to url: URL, zip64Above limit: UInt64,
                       isCancelled: @Sendable () -> Bool = { false }) throws {
        let fm = FileManager.default
        guard fm.createFile(atPath: url.path, contents: nil), let out = try? FileHandle(forWritingTo: url) else {
            throw SlimError.cannotWrite(folder: url.deletingLastPathComponent())
        }
        var done = false
        defer {
            try? out.close()
            if !done { try? fm.removeItem(at: url) }
        }
        struct Written { var entry: ZipEntry; var name: [UInt8]; var flags: UInt16; var crc: UInt32; var compressed: UInt64; var size: UInt64; var offset: UInt64; var big: Bool }
        var written: [Written] = []
        var position: UInt64 = 0

        for entry in entries {
            if isCancelled() { throw SlimError.cancelled }
            let name = Array(entry.name.utf8)
            guard !name.isEmpty, name.count <= 0xFFFF else { throw SlimError.damaged }
            let flags: UInt16 = name.allSatisfy { $0 < 128 } ? 0 : 0x0800      // bit 11: the name is UTF-8
            let isFolder = entry.name.hasSuffix("/")
            let source = folder.appendingPathComponent(entry.name)
            var size: UInt64 = 0
            var input: FileHandle?
            if !isFolder {
                guard let bytes = try? fm.attributesOfItem(atPath: source.path)[.size] as? UInt64,
                      let h = try? FileHandle(forReadingFrom: source) else {
                    throw SlimError.checkFailed("missing file for zip entry \(entry.name)")
                }
                size = bytes; input = h
            }
            defer { try? input?.close() }
            let stored = entry.stored || isFolder
            let big = size + size / 1000 + 1024 >= limit
            let headerOffset = position

            var header = Bytes()
            header.le32(0x04034b50); header.le16(big ? 45 : 20); header.le16(flags); header.le16(stored ? 0 : 8)
            header.le16(entry.dosTime); header.le16(entry.dosDate)
            header.le32(0)                                                     // checksum, patched below
            header.le32(big ? 0xFFFF_FFFF : 0); header.le32(big ? 0xFFFF_FFFF : 0)   // sizes, patched below
            header.le16(UInt16(name.count)); header.le16(big ? 20 : 0)
            header.raw(name)
            if big { header.le16(0x0001); header.le16(16); header.le64(0); header.le64(0) }
            try out.write(contentsOf: header.data)
            position += UInt64(header.data.count)

            var crc: UInt = 0
            var compressed: UInt64 = 0
            if let input {
                let deflater = stored ? nil : try Zlib(inflate: false)
                var remaining = size
                while true {
                    if isCancelled() { throw SlimError.cancelled }
                    let piece = remaining > 0 ? try readPiece(input, min(UInt64(chunk), remaining)) : Data()
                    remaining -= UInt64(piece.count)
                    crc = update(crc, piece)
                    if let deflater {
                        _ = try deflater.run(piece, finish: remaining == 0) { produced in
                            compressed += UInt64(produced.count)
                            try out.write(contentsOf: produced)
                        }
                    } else {
                        compressed += UInt64(piece.count)
                        try out.write(contentsOf: piece)
                    }
                    if remaining == 0 { break }
                }
                deflater?.end()
            }
            position += compressed

            // Go back and fill in the checksum and sizes.
            var patch = Bytes()
            patch.le32(UInt32(truncatingIfNeeded: crc))
            if !big { patch.le32(UInt32(compressed)); patch.le32(UInt32(size)) }
            try out.seek(toOffset: headerOffset + 14)
            try out.write(contentsOf: patch.data)
            if big {
                var sizes = Bytes(); sizes.le64(size); sizes.le64(compressed)
                try out.seek(toOffset: headerOffset + 30 + UInt64(name.count) + 4)
                try out.write(contentsOf: sizes.data)
            }
            try out.seek(toOffset: position)
            written.append(Written(entry: entry, name: name, flags: flags, crc: UInt32(truncatingIfNeeded: crc),
                                   compressed: compressed, size: size, offset: headerOffset, big: big))
        }

        let dirOffset = position
        var dir = Bytes()
        var anyBig = false
        for w in written {
            let bigOffset = w.offset >= limit
            anyBig = anyBig || w.big || bigOffset
            var extra = Bytes()
            if w.big { extra.le64(w.size); extra.le64(w.compressed) }
            if bigOffset { extra.le64(w.offset) }
            let stored = w.entry.stored || w.entry.name.hasSuffix("/")
            let version: UInt16 = (w.big || bigOffset) ? 45 : 20
            dir.le32(0x02014b50); dir.le16(max(version, w.entry.madeBy)); dir.le16(version); dir.le16(w.flags); dir.le16(stored ? 0 : 8)
            dir.le16(w.entry.dosTime); dir.le16(w.entry.dosDate); dir.le32(w.crc)
            dir.le32(w.big ? 0xFFFF_FFFF : UInt32(w.compressed)); dir.le32(w.big ? 0xFFFF_FFFF : UInt32(w.size))
            dir.le16(UInt16(w.name.count)); dir.le16(extra.data.isEmpty ? 0 : UInt16(extra.data.count + 4))
            dir.le16(0); dir.le16(0); dir.le16(0); dir.le32(w.entry.externalAttributes)
            dir.le32(bigOffset ? 0xFFFF_FFFF : UInt32(w.offset))
            dir.raw(w.name)
            if !extra.data.isEmpty { dir.le16(0x0001); dir.le16(UInt16(extra.data.count)); dir.raw([UInt8](extra.data)) }
        }
        let dirSize = UInt64(dir.data.count)
        let count = UInt64(written.count)
        let needs64 = anyBig || count >= 0xFFFF || dirOffset >= limit || dirSize >= limit
        var end = Bytes()
        if needs64 {
            end.le32(0x06064b50); end.le64(44); end.le16(45); end.le16(45); end.le32(0); end.le32(0)
            end.le64(count); end.le64(count); end.le64(dirSize); end.le64(dirOffset)
            end.le32(0x07064b50); end.le32(0); end.le64(dirOffset + dirSize); end.le32(1)
        }
        end.le32(0x06054b50); end.le16(0); end.le16(0)
        end.le16(count >= 0xFFFF ? 0xFFFF : UInt16(count)); end.le16(count >= 0xFFFF ? 0xFFFF : UInt16(count))
        end.le32(dirSize >= limit ? 0xFFFF_FFFF : UInt32(dirSize)); end.le32(dirOffset >= limit ? 0xFFFF_FFFF : UInt32(dirOffset))
        end.le16(0)
        try out.write(contentsOf: dir.data)
        try out.write(contentsOf: end.data)
        done = true
    }

    // MARK: Helpers

    /// The zip checksum of a piece of data.
    static func crc32(_ data: Data) -> UInt32 { UInt32(truncatingIfNeeded: update(0, data)) }

    private static func update(_ crc: UInt, _ data: Data) -> UInt {
        guard !data.isEmpty else { return crc }
        return data.withUnsafeBytes { raw in
            UInt(zlib.crc32(uLong(crc), raw.bindMemory(to: Bytef.self).baseAddress, uInt(raw.count)))
        }
    }

    private static let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> [UInt8] {
        if count == 0 { return [] }
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else { throw SlimError.damaged }
            return [UInt8](data)
        } catch { throw SlimError.damaged }
    }

    private static func readPiece(_ handle: FileHandle, _ count: UInt64) throws -> Data {
        guard let data = try? handle.read(upToCount: Int(count)), !data.isEmpty else { throw SlimError.damaged }
        return data
    }

    private static func le16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func le32(_ b: [UInt8], _ i: Int) -> UInt32 { UInt32(le16(b, i)) | UInt32(le16(b, i + 2)) << 16 }
    private static func le64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(le32(b, i)) | UInt64(le32(b, i + 4)) << 32 }

    private struct Bytes {
        var data = Data()
        mutating func le16(_ v: UInt16) { data.append(UInt8(v & 255)); data.append(UInt8(v >> 8)) }
        mutating func le32(_ v: UInt32) { le16(UInt16(v & 0xFFFF)); le16(UInt16(v >> 16)) }
        mutating func le64(_ v: UInt64) { le32(UInt32(v & 0xFFFF_FFFF)); le32(UInt32(v >> 32)) }
        mutating func raw(_ b: [UInt8]) { data.append(contentsOf: b) }
    }

    /// A raw deflate stream (no zlib header), in either direction.
    /// zlib keeps a pointer back to its stream record, so the record must not move: it lives on the heap.
    private final class Zlib {
        private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        private let inflating: Bool
        private var open = false

        init(inflate: Bool) throws {
            inflating = inflate
            stream.initialize(to: z_stream())
            let size = Int32(MemoryLayout<z_stream>.size)
            let status = inflate
                ? inflateInit2_(stream, -MAX_WBITS, ZLIB_VERSION, size)
                : deflateInit2_(stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, size)
            guard status == Z_OK else { throw SlimError.toolFailed("zlib init \(status)") }
            open = true
        }

        deinit {
            end()
            stream.deinitialize(count: 1)
            stream.deallocate()
        }

        /// Feeds one piece in and hands every produced piece to `sink`. Returns true once the stream has ended.
        func run(_ input: Data, finish: Bool, sink: (Data) throws -> Void) throws -> Bool {
            var ended = false
            var buffer = [UInt8](repeating: 0, count: 1 << 18)
            try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.pointee.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                stream.pointee.avail_in = uInt(raw.count)
                defer { stream.pointee.next_in = nil; stream.pointee.avail_in = 0 }
                while true {
                    let (status, produced): (Int32, Int) = buffer.withUnsafeMutableBufferPointer { out in
                        stream.pointee.next_out = out.baseAddress
                        stream.pointee.avail_out = uInt(out.count)
                        let s = inflating ? zlib.inflate(stream, Z_NO_FLUSH) : zlib.deflate(stream, finish ? Z_FINISH : Z_NO_FLUSH)
                        return (s, out.count - Int(stream.pointee.avail_out))
                    }
                    if produced > 0 { try sink(Data(buffer[0..<produced])) }
                    if status == Z_STREAM_END { ended = true; break }
                    // Z_BUF_ERROR only means "nothing more can be done with this input".
                    guard status == Z_OK || status == Z_BUF_ERROR else { throw SlimError.damaged }
                    if stream.pointee.avail_in == 0 && stream.pointee.avail_out != 0 { break }
                    if status == Z_BUF_ERROR && produced == 0 { break }
                }
            }
            return ended
        }

        func end() {
            guard open else { return }
            open = false
            if inflating { inflateEnd(stream) } else { deflateEnd(stream) }
        }
    }
}
