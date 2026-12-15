import CoreGraphics
import CryptoKit
import Foundation

/// Shrinks one Keynote file. Every file inside keeps its exact name and type. Only the bytes of pictures
/// and movies in `Data/` change, plus their checksums in `Index/Metadata.iwa` (docs/findings.md, S1).
///
/// Each picture and movie is sized by how large the deck shows it, read from the deck's index
/// (`KeynoteLayout`; docs/design.md, section 17). A file whose uses cannot all be found with certainty
/// keeps the plain long-side cap.
public enum KeynoteHandler {
    static let notListed = "not in the file's own list"

    public static func shrink(input: URL, output: URL, context: HandlerContext) throws -> Report {
        try context.checkCancelled()
        let fm = FileManager.default
        context.progress(.stage("Reading"))
        let package = try KeynotePackage(input: input, workFolder: context.workFolder, isCancelled: context.isCancelled)
        let movieFolder = context.workFolder.appendingPathComponent("key-movies")
        try fm.createDirectory(at: movieFolder, withIntermediateDirectories: true)
        guard let listData = try? Data(contentsOf: package.checksumListURL) else { throw SlimError.oldKeynote }
        var list = try IWAPatcher(listData)
        let rawLength = list.raw.count
        // Read before anything changes. nil: the index cannot be read with certainty, so caps only.
        let layout = KeynoteLayout.read(indexRoot: package.indexRoot)
        let settings = context.level.settings

        /// `shown`: the pixels the file needs where the deck shows it largest. nil: cannot tell.
        struct Item { let url: URL; let kind: ItemKind; let container: String?; let oldDigest: Data; let oldBytes: Int64; let shown: CGSize? }
        var report = Report()
        var pictures: [Item] = [], movies: [Item] = []
        for url in package.mediaFiles() {
            try context.checkCancelled()
            let kind: ItemKind
            var container: String?
            switch MediaSniffer.type(of: url) {
            case .jpeg, .png, .tiff: kind = .picture
            case .movie:
                // The name and the type must stay, so only containers that can hold H.264 are touched.
                guard let c = Self.container(of: url) else { continue }
                kind = .movie; container = c
            default: continue                 // HEIC, GIF, PDF, SVG, sound: left alone
            }
            let bytes = fileSize(url)
            // Keynote knows each media file by its checksum. A file whose checksum cannot be found exactly
            // once cannot be kept truthful, so it is not touched.
            guard list.canEncode, let digest = sha1(of: url), list.count(of: digest) == 1 else {
                report.items.append(ItemReport(name: url.lastPathComponent, kind: kind, oldBytes: bytes, newBytes: bytes, action: .kept(reason: notListed)))
                continue
            }
            let shown = layout?.neededPixels(url.lastPathComponent, digest: digest, longEdge: settings.keynoteLongEdge)
            let item = Item(url: url, kind: kind, container: container, oldDigest: digest, oldBytes: bytes, shown: shown)
            if kind == .picture { pictures.append(item) } else { movies.append(item) }
        }

        // Pictures, several at a time. Sized by how large they are shown; where that is unknown, the longest side is capped.
        context.progress(.stage("Pictures"))
        if !pictures.isEmpty { context.progress(.item(done: 0, total: pictures.count, label: "picture")) }
        let cap = CGFloat(settings.keynoteLongEdge)
        let outcomes = Locked<[Int: ImageOutcome]>([:])
        let done = Locked<Int>(0)
        DispatchQueue.concurrentPerform(iterations: pictures.count) { i in
            if context.isCancelled() { return }
            let url = pictures[i].url
            let source = MediaSniffer.type(of: url)
            let size = ImageShrinker.pixelSize(of: url) ?? CGSize(width: 1, height: 1)
            var needed = size.width >= size.height ? CGSize(width: cap, height: 1) : CGSize(width: 1, height: cap)
            var magnified = false
            if let shown = pictures[i].shown {
                needed = shown
                // Shown with few source pixels per inch, a picture is magnified and so are compression marks:
                // the gentle limits apply, as for PowerPoint.
                magnified = size.width < shown.width * PPTXHandler.magnifiedBelowPPI / settings.pptxPPI
            }
            if let out = ImageShrinker.shrink(url, needed: needed, format: .sameAsSource, level: context.level, strictGuard: magnified), out.type == source {
                outcomes.update { $0[i] = out }
            }
            let n = done.update { $0 += 1; return $0 }
            context.progress(.item(done: n, total: pictures.count, label: "picture"))
        }
        try context.checkCancelled()

        var changed = false
        let kept = "no safe gain"
        let found = outcomes.value
        for (i, item) in pictures.enumerated() {
            let name = item.url.lastPathComponent
            guard let out = found[i], list.replace(item.oldDigest, with: Data(Insecure.SHA1.hash(data: out.data))) else {
                report.items.append(ItemReport(name: name, kind: .picture, oldBytes: item.oldBytes, newBytes: item.oldBytes, action: .kept(reason: kept)))
                continue
            }
            try out.data.write(to: item.url, options: .atomic)
            changed = true
            report.items.append(ItemReport(name: name, kind: .picture, oldBytes: item.oldBytes, newBytes: Int64(out.data.count), action: .shrunk))
        }

        // Movies, one at a time: the encoder already uses every core.
        if !movies.isEmpty { context.progress(.stage("Movies")); context.progress(.item(done: 0, total: movies.count, label: "movie")) }
        for (i, item) in movies.enumerated() {
            try context.checkCancelled()
            let name = item.url.lastPathComponent
            // Like a picture, a movie needs no more pixels than the frame it plays in.
            if let new = try MovieShrinker.shrink(item.url, target: .keynote(container: item.container ?? "mov"), level: context.level,
                                                 tools: context.tools, into: movieFolder, shown: item.shown, isCancelled: context.isCancelled),
               let digest = sha1(of: new), list.replace(item.oldDigest, with: digest) {
                try fm.removeItem(at: item.url)
                try fm.moveItem(at: new, to: item.url)
                changed = true
                report.items.append(ItemReport(name: name, kind: .movie, oldBytes: item.oldBytes, newBytes: fileSize(item.url), action: .shrunk))
            } else {
                report.items.append(ItemReport(name: name, kind: .movie, oldBytes: item.oldBytes, newBytes: item.oldBytes, action: .kept(reason: kept)))
            }
            context.progress(.item(done: i + 1, total: movies.count, label: "movie"))
        }

        if changed {
            let fresh = list.encoded()
            // Read it back before trusting it: same decoded bytes, same length as before.
            guard let check = try? IWAPatcher(fresh), check.raw == list.raw, check.raw.count == rawLength else {
                throw SlimError.checkFailed("the checksum list could not be rewritten")
            }
            try fresh.write(to: package.checksumListURL, options: .atomic)
        }

        context.progress(.stage("Saving"))
        var keep = false
        defer { if !keep { try? fm.removeItem(at: output) } }
        try package.rebuild(to: output, indexChanged: changed, isCancelled: context.isCancelled)
        guard try package.namesMatchOriginal(output) else { throw SlimError.checkFailed("the list of names changed") }
        switch package.form {
        case .singleFile: try ZipArchive.verify(output, isCancelled: context.isCancelled)
        case .folder: try ZipArchive.verify(output.appendingPathComponent("Index.zip"), isCancelled: context.isCancelled)
        }
        keep = true
        return report
    }

    /// The movie container, read from the file itself: "mov", "mp4" or "m4v". nil for anything else
    /// (AVI, Matroska, ...), which cannot hold the new movie under the old name and type.
    static func container(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let b = [UInt8]((try? handle.read(upToCount: 12)) ?? Data())
        guard b.count >= 8, let box = String(bytes: b[4..<8], encoding: .ascii) else { return nil }
        if ["moov", "mdat", "wide", "free", "skip", "pnot"].contains(box) { return "mov" }      // QuickTime from before "ftyp"
        guard box == "ftyp", b.count >= 12, let brand = String(bytes: b[8..<12], encoding: .ascii) else { return nil }
        if brand == "qt  " { return "mov" }
        if brand.hasPrefix("M4V") { return "m4v" }
        if ["isom", "iso2", "iso4", "iso5", "iso6", "mp41", "mp42", "avc1", "mmp4", "MSNV", "dash"].contains(brand) { return "mp4" }
        return nil
    }

    /// SHA-1 of a file, read in pieces. This is the checksum Keynote itself stores, not a security measure.
    static func sha1(of url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hash = Insecure.SHA1()
        do {
            // At the end of the file the read gives nil or nothing.
            while let piece = try handle.read(upToCount: 1 << 22), !piece.isEmpty { hash.update(data: piece) }
        } catch { return nil }
        return Data(hash.finalize())
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
    }
}
