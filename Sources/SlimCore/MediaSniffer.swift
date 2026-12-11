import Foundation

public enum MediaType: Sendable, Equatable { case jpeg, png, tiff, gif, heic, movie, other }

/// Decides what a media file is from its first bytes. File extensions are ignored on purpose.
public enum MediaSniffer {
    public static func type(of url: URL) -> MediaType {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .other }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 32)) ?? Data())
        return type(ofHeader: head)
    }

    static func type(ofHeader b: [UInt8]) -> MediaType {
        func starts(_ sig: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + sig.count && Array(b[offset..<offset + sig.count]) == sig
        }
        func tag(at offset: Int) -> String? {
            guard b.count >= offset + 4 else { return nil }
            return String(bytes: b[offset..<offset + 4], encoding: .ascii)
        }
        if starts([0xFF, 0xD8, 0xFF]) { return .jpeg }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return .tiff }
        if starts(Array("GIF8".utf8)) { return .gif }
        if let box = tag(at: 4) {
            if box == "ftyp" {
                let stills: Set<String> = ["heic", "heix", "hevc", "heim", "heis", "hevm", "hevs", "mif1", "msf1", "avif", "avis"]
                if let brand = tag(at: 8), stills.contains(brand) { return .heic }
                return .movie
            }
            if ["moov", "mdat", "wide", "free", "skip", "pnot"].contains(box) { return .movie }
        }
        if starts(Array("RIFF".utf8)), tag(at: 8) == "AVI " { return .movie }
        if starts([0x1A, 0x45, 0xDF, 0xA3]) { return .movie }                       // Matroska, WebM
        if starts([0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11]) { return .movie } // ASF, WMV
        if starts([0x00, 0x00, 0x01, 0xBA]) || starts([0x00, 0x00, 0x01, 0xB3]) { return .movie } // MPEG
        return .other
    }
}
