import CoreGraphics
import Foundation

/// How large each picture and movie of a Keynote deck is shown on its slides, read from the deck's index.
///
/// Apple does not document the format. Everything here rests on what test S5 measured on real decks and
/// checked against Keynote's own slide exports (docs/findings.md, "S5"; docs/design.md, section 17).
/// The rule throughout: a media file gets a size only if every one of its uses is found and understood.
/// Otherwise the layout says nothing about it and the caller keeps its long-side cap.
public struct KeynoteLayout {
    /// The slide size in points.
    public let slideSize: CGSize

    private struct Entry { let digest: Data; let size: CGSize }
    /// File name in `Data/` -> checksum and shown size in points.
    private let shown: [String: Entry]

    /// Keynote's numbers for the kinds of record Slim reads.
    private enum Kind {
        static let show = 2, slide = 5, build = 8, picture = 3005, movie = 3007, group = 3008, mediaList = 11006
    }

    /// How many media files have a size.
    public var sizedFiles: Int { shown.count }

    /// Reads every `.iwa` file below `indexRoot/Index`. nil when the index cannot be read with certainty;
    /// the deck is then handled as before, with caps only.
    public static func read(indexRoot: URL) -> KeynoteLayout? {
        let index = indexRoot.appendingPathComponent("Index")
        guard let walker = FileManager.default.enumerator(atPath: index.path) else { return nil }
        var names: [String] = []
        for case let path as String in walker where (path as NSString).pathExtension.lowercased() == "iwa" { names.append(path) }
        guard !names.isEmpty else { return nil }
        var records: [IWARecord] = []
        for name in names.sorted() {
            // A use of a media file could hide in a file that does not read, so one such file settles it.
            guard let more = try? IWAReader.records(file: index.appendingPathComponent(name)) else { return nil }
            records += more
        }
        return KeynoteLayout(records: records)
    }

    init?(records: [IWARecord]) {
        // Records by id. An id that two different archives claim cannot be followed.
        var byID: [UInt64: IWARecord] = [:]
        for r in records {
            if let other = byID[r.archive] {
                // Messages of one archive share its id, and all of them are marked unsure.
                if r.certain || other.certain { return nil }
            } else {
                byID[r.archive] = r
            }
        }

        // The slide size, from the one show record.
        let shows = records.filter { $0.type == Kind.show }
        guard shows.count == 1, shows[0].certain, let showFields = try? Proto.fields(shows[0].payload),
              let slide = showFields.size(4), Self.usable(slide) else { return nil }
        slideSize = slide

        // The deck's own list of media files: id, checksum, name.
        let lists = records.filter { $0.type == Kind.mediaList }
        guard lists.count == 1, lists[0].certain, let listFields = try? Proto.fields(lists[0].payload) else { return nil }
        struct Listed { let id: UInt64; let digest: Data; let name: String }
        var listed: [Listed] = []
        var idCount: [UInt64: Int] = [:], nameCount: [String: Int] = [:]
        for raw in listFields.all(4) {
            // An entry that does not read names no file, so its file simply gets no size.
            guard let f = try? Proto.fields(raw), let id = f.varint(1), let digest = f.bytes(2), !digest.isEmpty,
                  let name = (f.text(4) ?? f.text(3)).map(Self.key), !name.isEmpty else { continue }
            listed.append(Listed(id: id, digest: Data(digest), name: name))
            idCount[id, default: 0] += 1
            nameCount[name, default: 0] += 1
        }

        // Animations. One whose target cannot be read could enlarge anything, so the deck is unsure.
        var factor: [UInt64: Double] = [:]
        var unsure: Set<UInt64> = []
        for r in records where r.type == Kind.build {
            guard let f = try? Proto.fields(r.payload), let target = f.reference(1) else { return nil }
            guard r.certain, let attributes = f.message(4), let animation = attributes.message(18), let kind = animation.text(1) else {
                unsure.insert(target); continue
            }
            switch kind {
            case "In", "Out":
                break           // the object appears or leaves; it rests at its own size
            case "Action":
                switch animation.text(2) {
                case "apple:action-scale":
                    guard let scale = attributes.double(11), scale.isFinite, scale > 0 else { unsure.insert(target); continue }
                    // Several Scale actions multiply. That can only overestimate.
                    if scale > 1 { factor[target, default: 1] *= scale }
                case "apple:action-motion-path", "apple:action-rotation", "apple:action-opacity":
                    break       // moves, turns or fades; the size stays
                default:
                    unsure.insert(target)
                }
            default:
                unsure.insert(target)
            }
        }

        /// The size a picture or movie record is shown at, enlarged by every Scale action on it and on the
        /// groups above it. nil unless the chain of parents leads through groups to a slide.
        func shownSize(_ r: IWARecord) -> CGSize? {
            guard r.certain, !unsure.contains(r.archive), let fields = try? Proto.fields(r.payload),
                  let drawable = fields.message(1), let size = drawable.message(1)?.size(2), Self.usable(size) else { return nil }
            var scale = factor[r.archive] ?? 1
            var parent = drawable.reference(2)
            for _ in 0..<64 {
                guard let id = parent, let p = byID[id], p.certain, !unsure.contains(id) else { return nil }
                if p.type == Kind.slide {
                    let out = CGSize(width: size.width * scale, height: size.height * scale)
                    return Self.usable(out) ? out : nil
                }
                // A group places what is inside it and does not stretch it (S5).
                guard p.type == Kind.group, let group = (try? Proto.fields(p.payload))?.message(1) else { return nil }
                scale *= factor[id] ?? 1
                parent = group.reference(2)
            }
            return nil          // deeper than any real deck, or a loop
        }

        // Every record that uses a media file, whatever kind it is.
        var users: [UInt64: [IWARecord]] = [:]
        for r in records { for d in Set(r.dataRefs) { users[d, default: []].append(r) } }

        var out: [String: Entry] = [:]
        for item in listed where idCount[item.id] == 1 && nameCount[item.name] == 1 {
            guard let uses = users[item.id], !uses.isEmpty else { continue }
            var need = CGSize.zero
            var certain = true
            for use in uses {
                guard use.type == Kind.picture || use.type == Kind.movie, let size = shownSize(use) else { certain = false; break }
                need = CGSize(width: max(need.width, size.width), height: max(need.height, size.height))
            }
            if certain { out[item.name] = Entry(digest: item.digest, size: need) }
        }
        shown = out
    }

    /// The size in points the file is shown at where it is shown largest. nil: cannot tell.
    /// `digest` is the file's SHA-1; a file with another checksum than the deck lists is not that file.
    public func shownPoints(_ fileName: String, digest: Data) -> CGSize? {
        guard let entry = shown[Self.key(fileName)], entry.digest == digest else { return nil }
        return entry.size
    }

    /// The pixels the file needs at a level. The slide's long side maps to `longEdge` pixels, so a picture
    /// that fills the slide gets what the plain long-side cap gave it.
    public func neededPixels(_ fileName: String, digest: Data, longEdge: Int) -> CGSize? {
        guard let points = shownPoints(fileName, digest: digest) else { return nil }
        let perPoint = CGFloat(longEdge) / max(slideSize.width, slideSize.height)
        return CGSize(width: max(1, (points.width * perPoint - 1e-6).rounded(.up)), height: max(1, (points.height * perPoint - 1e-6).rounded(.up)))
    }

    private static func usable(_ s: CGSize) -> Bool { s.width.isFinite && s.height.isFinite && s.width > 0 && s.height > 0 }

    /// File names compare the same whether an accented letter is stored as one sign or as letter plus accent.
    private static func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping }
}
