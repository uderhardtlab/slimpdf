import CoreGraphics
import Foundation

/// One value of a protobuf message, read without knowing the message's schema.
enum ProtoValue: Equatable {
    case varint(UInt64)
    case fixed32(UInt32)
    case fixed64(UInt64)
    case bytes([UInt8])
}

struct ProtoField: Equatable {
    let number: Int
    let value: ProtoValue

    var bytes: [UInt8]? { if case .bytes(let b) = value { return b }; return nil }
}

/// Reads protobuf, the encoding Keynote uses inside its `.iwa` files. Apple publishes no schema, so this
/// only splits a message into numbered fields. What a field means is decided by the caller, from what
/// test S5 measured on real decks (docs/findings.md).
enum Proto {
    /// The fields of one message, in file order. Throws `SlimError.damaged` unless the bytes parse to the last one.
    static func fields(_ b: [UInt8]) throws -> [ProtoField] {
        var out: [ProtoField] = []
        var p = 0
        while p < b.count {
            let key = try varint(b, &p)
            let number = key >> 3
            guard number > 0, number <= UInt64(Int32.max) else { throw SlimError.damaged }
            let value: ProtoValue
            switch key & 7 {
            case 0:
                value = .varint(try varint(b, &p))
            case 1:
                guard b.count - p >= 8 else { throw SlimError.damaged }
                var v: UInt64 = 0
                for i in 0..<8 { v |= UInt64(b[p + i]) << (8 * UInt64(i)) }
                value = .fixed64(v); p += 8
            case 2:
                let length = try varint(b, &p)
                guard length <= UInt64(b.count - p) else { throw SlimError.damaged }
                value = .bytes(Array(b[p..<(p + Int(length))])); p += Int(length)
            case 5:
                guard b.count - p >= 4 else { throw SlimError.damaged }
                var v: UInt32 = 0
                for i in 0..<4 { v |= UInt32(b[p + i]) << (8 * UInt32(i)) }
                value = .fixed32(v); p += 4
            default:
                throw SlimError.damaged        // groups and unknown kinds: Keynote writes none
            }
            out.append(ProtoField(number: Int(number), value: value))
        }
        return out
    }

    /// One variable-length whole number at `p`, which moves past it.
    static func varint(_ b: [UInt8], _ p: inout Int) throws -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard p < b.count, shift < 64 else { throw SlimError.damaged }
            let byte = b[p]; p += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
            shift += 7
        }
    }

    /// A list of whole numbers stored back to back in one bytes field.
    static func packed(_ b: [UInt8]) throws -> [UInt64] {
        var out: [UInt64] = []
        var p = 0
        while p < b.count { out.append(try varint(b, &p)) }
        return out
    }
}

/// Reading single fields. Each helper answers nil unless the field is there exactly once and of the right
/// kind: a field Slim cannot read with certainty counts as not read.
extension Array where Element == ProtoField {
    private func one(_ number: Int) -> ProtoValue? {
        var found: ProtoValue?
        for f in self where f.number == number {
            if found != nil { return nil }
            found = f.value
        }
        return found
    }

    func varint(_ number: Int) -> UInt64? { if case .varint(let v)? = one(number) { return v }; return nil }
    func float(_ number: Int) -> Float? { if case .fixed32(let v)? = one(number) { return Float(bitPattern: v) }; return nil }
    func double(_ number: Int) -> Double? { if case .fixed64(let v)? = one(number) { return Double(bitPattern: v) }; return nil }
    func bytes(_ number: Int) -> [UInt8]? { if case .bytes(let b)? = one(number) { return b }; return nil }
    func text(_ number: Int) -> String? { bytes(number).flatMap { String(bytes: $0, encoding: .utf8) } }
    /// The nested message in this field, if it parses.
    func message(_ number: Int) -> [ProtoField]? { bytes(number).flatMap { try? Proto.fields($0) } }
    /// Keynote points at another record with a small message whose field 1 is that record's id.
    func reference(_ number: Int) -> UInt64? { message(number)?.varint(1) }
    /// A width and a height, stored as two floats.
    func size(_ number: Int) -> CGSize? {
        guard let m = message(number), let w = m.float(1), let h = m.float(2) else { return nil }
        return CGSize(width: CGFloat(w), height: CGFloat(h))
    }
    /// Every bytes field with this number, for lists.
    func all(_ number: Int) -> [[UInt8]] { compactMap { $0.number == number ? $0.bytes : nil } }
}

/// One record of a Keynote `.iwa` file.
struct IWARecord {
    /// The id other records use to point at this one.
    let archive: UInt64
    /// Keynote's number for the kind of record (3005 is a picture, 3007 a movie, ...).
    let type: Int
    let payload: [UInt8]
    /// Ids of the media files this record uses, as its header lists them.
    let dataRefs: [UInt64]
    /// False when the record is not simply "one id, one message": Keynote amends such a record with a
    /// second message, or flags it to be merged into another. Slim does not apply those, so it must not
    /// rely on what the record says.
    let certain: Bool
}

/// Splits the decoded bytes of an `.iwa` file into records.
///
/// The bytes are a row of archives: a length, a header, then one payload per message the header lists.
/// Header: field 1 the id, field 2 one entry per message. Entry: field 1 the type, field 3 the payload's
/// length, field 6 the media ids the message uses (measured in S5, docs/findings.md).
enum IWAReader {
    static func records(_ raw: Data) throws -> [IWARecord] {
        let b = [UInt8](raw)
        var out: [IWARecord] = []
        var p = 0
        while p < b.count {
            let headerLength = try Proto.varint(b, &p)
            guard headerLength <= UInt64(b.count - p) else { throw SlimError.damaged }
            let header = try Proto.fields(Array(b[p..<(p + Int(headerLength))]))
            p += Int(headerLength)
            guard let id = header.varint(1) else { throw SlimError.damaged }
            let entries = header.all(2)
            guard entries.count == header.filter({ $0.number == 2 }).count else { throw SlimError.damaged }
            // Anything beyond "id and messages" (the merge flag) makes every message of this archive unsure.
            let plainHeader = header.allSatisfy { $0.number == 1 || $0.number == 2 }
            for entry in entries {
                let info = try Proto.fields(entry)
                guard let type = info.varint(1), let length = info.varint(3), length <= UInt64(b.count - p) else { throw SlimError.damaged }
                var data: [UInt64] = []
                for f in info where f.number == 6 {
                    switch f.value {
                    case .bytes(let list): data += try Proto.packed(list)
                    case .varint(let one): data.append(one)
                    default: throw SlimError.damaged
                    }
                }
                // Fields 1 to 6 are type, version, length, field list, record ids, media ids. More means a patch.
                let plainEntry = info.allSatisfy { (1...6).contains($0.number) }
                out.append(IWARecord(archive: id, type: Int(clamping: type), payload: Array(b[p..<(p + Int(length))]), dataRefs: data,
                                     certain: entries.count == 1 && plainHeader && plainEntry))
                p += Int(length)
            }
        }
        return out
    }

    /// The records of one `.iwa` file on disk.
    static func records(file url: URL) throws -> [IWARecord] {
        guard let data = try? Data(contentsOf: url) else { throw SlimError.damaged }
        return try records(IWAPatcher(data).raw)
    }
}
