import Foundation

/// Reads and rewrites one Keynote `.iwa` file far enough to swap a stored checksum.
///
/// An `.iwa` file is a row of chunks: a zero byte, a 3-byte little-endian length, then that many bytes of
/// raw Snappy data (no stream header, no checksums). Decoded and joined, the chunks form one record stream.
/// Slim never interprets the records. It only replaces 20-byte SHA-1 values that it can find exactly once,
/// and writes every chunk back at its original decoded size (docs/findings.md, S1).
struct IWAPatcher {
    /// The decoded bytes of all chunks, joined.
    private(set) var raw: Data
    /// Decoded size of each chunk, in file order.
    let chunkSizes: [Int]

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        var out: [UInt8] = []
        var sizes: [Int] = []
        var p = 0
        while p < bytes.count {
            guard p + 4 <= bytes.count, bytes[p] == 0 else { throw SlimError.damaged }
            let length = Int(bytes[p + 1]) | Int(bytes[p + 2]) << 8 | Int(bytes[p + 3]) << 16
            p += 4
            guard length <= bytes.count - p else { throw SlimError.damaged }
            let before = out.count
            try Self.unsnap(bytes, p, p + length, into: &out)
            sizes.append(out.count - before)
            p += length
        }
        raw = Data(out)
        chunkSizes = sizes
    }

    /// How often these bytes occur in the decoded file.
    func count(of digest: Data) -> Int {
        guard !digest.isEmpty else { return 0 }
        var n = 0
        var from = raw.startIndex
        while let r = raw.range(of: digest, in: from..<raw.endIndex) {
            n += 1
            from = r.lowerBound + 1
        }
        return n
    }

    /// Swaps `old` for `new` if `old` occurs exactly once and both have the same length. Otherwise changes nothing.
    mutating func replace(_ old: Data, with new: Data) -> Bool {
        guard old.count == new.count, count(of: old) == 1, let r = raw.range(of: old) else { return false }
        raw.replaceSubrange(r, with: new)
        return true
    }

    /// The file again, every chunk at its original decoded size, each written as one plain Snappy literal.
    func encoded() -> Data {
        var out = Data()
        var p = raw.startIndex
        for size in chunkSizes {
            var body: [UInt8] = []
            var n = size
            while n >= 128 { body.append(UInt8(n & 127 | 128)); n >>= 7 }
            body.append(UInt8(n))
            if size > 0 {
                let m = size - 1
                if m < 60 { body.append(UInt8(m << 2)) }
                else if m < 1 << 8 { body += [60 << 2, UInt8(m)] }
                else if m < 1 << 16 { body += [61 << 2, UInt8(m & 255), UInt8(m >> 8)] }
                else if m < 1 << 24 { body += [62 << 2, UInt8(m & 255), UInt8(m >> 8 & 255), UInt8(m >> 16)] }
                else { body += [63 << 2, UInt8(m & 255), UInt8(m >> 8 & 255), UInt8(m >> 16 & 255), UInt8(m >> 24)] }
            }
            let length = body.count + size
            out.append(contentsOf: [0, UInt8(length & 255), UInt8(length >> 8 & 255), UInt8(length >> 16 & 255)])
            out.append(contentsOf: body)
            out.append(raw[p..<(p + size)])
            p += size
        }
        return out
    }

    /// Whether `encoded()` can express every chunk: the chunk header holds only 3 bytes of length.
    var canEncode: Bool { chunkSizes.allSatisfy { $0 + 10 < 1 << 24 } }

    /// Decodes one raw Snappy block `b[start..<end]` onto the end of `out`.
    private static func unsnap(_ b: [UInt8], _ start: Int, _ end: Int, into out: inout [UInt8]) throws {
        var p = start
        var expected = 0, shift = 0
        while true {
            guard p < end, shift <= 28 else { throw SlimError.damaged }
            let byte = Int(b[p]); p += 1
            expected |= (byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        let base = out.count
        out.reserveCapacity(base + expected)
        while p < end {
            let tag = Int(b[p]); p += 1
            var length: Int, offset = 0
            switch tag & 3 {
            case 0:
                length = tag >> 2
                if length >= 60 {
                    let extra = length - 59
                    guard p + extra <= end else { throw SlimError.damaged }
                    length = 0
                    for i in 0..<extra { length |= Int(b[p + i]) << (8 * i) }
                    p += extra
                }
                length += 1
                guard length <= end - p, out.count - base + length <= expected else { throw SlimError.damaged }
                out.append(contentsOf: b[p..<(p + length)])
                p += length
                continue
            case 1:
                guard p + 1 <= end else { throw SlimError.damaged }
                length = (tag >> 2 & 7) + 4
                offset = (tag >> 5) << 8 | Int(b[p]); p += 1
            case 2:
                guard p + 2 <= end else { throw SlimError.damaged }
                length = (tag >> 2) + 1
                offset = Int(b[p]) | Int(b[p + 1]) << 8; p += 2
            default:
                guard p + 4 <= end else { throw SlimError.damaged }
                length = (tag >> 2) + 1
                offset = Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16 | Int(b[p + 3]) << 24; p += 4
            }
            // A copy reaches back into what this block has produced so far, and may overlap itself.
            guard offset > 0, offset <= out.count - base, out.count - base + length <= expected else { throw SlimError.damaged }
            var from = out.count - offset
            for _ in 0..<length { out.append(out[from]); from += 1 }
        }
        guard out.count - base == expected else { throw SlimError.damaged }
    }
}
