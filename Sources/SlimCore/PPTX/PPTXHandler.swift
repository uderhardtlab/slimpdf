import CoreGraphics
import Foundation

/// Shrinks one PowerPoint file.
public enum PPTXHandler {
    /// Pictures shown at fewer source pixels per inch than this are magnified on the slide, and so are
    /// any compression marks. They get the gentle quality thresholds at every level (docs/findings.md, S3).
    static let magnifiedBelowPPI = 110.0

    /// Builds the shrunk file at `output` and runs the safety checks of the design (section 10).
    /// Throws without leaving anything at `output` if a check fails.
    public static func shrink(input: URL, output: URL, context: HandlerContext) throws -> Report {
        try context.checkCancelled()
        if let handle = try? FileHandle(forReadingFrom: input) {
            let head = [UInt8]((try? handle.read(upToCount: 8)) ?? Data())
            try? handle.close()
            // A password-locked PowerPoint file is not a zip but an OLE container.
            if head.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw SlimError.passwordProtected }
        }
        let fm = FileManager.default
        let entries = try ZipArchive.list(input)
        let root = context.workFolder.appendingPathComponent("pptx")
        let movieFolder = context.workFolder.appendingPathComponent("pptx-movies")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: movieFolder, withIntermediateDirectories: true)

        context.progress(.stage("Reading"))
        try ZipArchive.extract(input, to: root, isCancelled: context.isCancelled)
        var package = try PPTXPackage(root: root)
        let names = entries.map(\.name).filter { !$0.hasSuffix("/") }
        let problemsBefore = problems(root: root, names: names)

        let settings = context.level.settings
        let need = PPTXGeometry.neededPixels(package: package, ppi: settings.pptxPPI)
        let slidePixels = CGSize(width: package.slideSizeEMU.width / PPTXGeometry.emuPerInch * settings.pptxPPI,
                                 height: package.slideSizeEMU.height / PPTXGeometry.emuPerInch * settings.pptxPPI)
        var pictures: [String] = [], movies: [String] = []
        for path in package.mediaFiles() {
            switch MediaSniffer.type(of: root.appendingPathComponent(path)) {
            case .jpeg, .png, .tiff: pictures.append(path)
            case .movie: movies.append(path)
            default: break          // EMF, WMF, SVG, PDF, GIF, JPEG XR, sound: left alone
            }
        }

        // Pictures, several at a time.
        context.progress(.stage("Pictures"))
        if !pictures.isEmpty { context.progress(.item(done: 0, total: pictures.count, label: "picture")) }
        let outcomes = Locked<[Int: ImageOutcome]>([:])
        let done = Locked<Int>(0)
        DispatchQueue.concurrentPerform(iterations: pictures.count) { i in
            if context.isCancelled() { return }
            let url = root.appendingPathComponent(pictures[i])
            let needed = need[pictures[i]] ?? slidePixels
            let magnified = ImageShrinker.pixelSize(of: url).map { $0.width < needed.width * magnifiedBelowPPI / settings.pptxPPI } ?? false
            if let out = ImageShrinker.shrink(url, needed: needed, format: .jpegIfPhotoLike, level: context.level, strictGuard: magnified) {
                outcomes.update { $0[i] = out }
            }
            let n = done.update { $0 += 1; return $0 }
            context.progress(.item(done: n, total: pictures.count, label: "picture"))
        }
        try context.checkCancelled()

        var report = Report()
        var renamed: [String: String] = [:]
        let found = outcomes.value
        for (i, path) in pictures.enumerated() {
            let url = root.appendingPathComponent(path)
            let oldBytes = fileSize(url)
            let name = (path as NSString).lastPathComponent
            guard let out = found[i] else {
                report.items.append(ItemReport(name: name, kind: .picture, oldBytes: oldBytes, newBytes: oldBytes, action: .kept(reason: "no safe gain")))
                continue
            }
            if out.type == MediaSniffer.type(of: url) {
                try out.data.write(to: url, options: .atomic)
            } else {
                let stem = (path as NSString).deletingPathExtension
                let final = try package.renameMedia(path, to: stem + (out.type == .jpeg ? ".jpg" : ".png"))
                try out.data.write(to: root.appendingPathComponent(final), options: .atomic)
                renamed[path] = final
            }
            report.items.append(ItemReport(name: name, kind: .picture, oldBytes: oldBytes, newBytes: Int64(out.data.count), action: .shrunk))
        }

        // Movies, one at a time: the encoder already uses every core.
        if !movies.isEmpty { context.progress(.stage("Movies")); context.progress(.item(done: 0, total: movies.count, label: "movie")) }
        for (i, path) in movies.enumerated() {
            try context.checkCancelled()
            let url = root.appendingPathComponent(path)
            let oldBytes = fileSize(url)
            let name = (path as NSString).lastPathComponent
            // Like a picture, a movie needs no more pixels than the frame it plays in.
            if let new = try MovieShrinker.shrink(url, target: .powerpoint, level: context.level, tools: context.tools,
                                                 into: movieFolder, shown: need[path], isCancelled: context.isCancelled) {
                var final = path
                if (path as NSString).pathExtension.lowercased() != "mp4" {
                    final = try package.renameMedia(path, to: (path as NSString).deletingPathExtension + ".mp4")
                    renamed[path] = final
                }
                let dest = root.appendingPathComponent(final)
                try fm.removeItem(at: dest)
                try fm.moveItem(at: new, to: dest)
                report.items.append(ItemReport(name: name, kind: .movie, oldBytes: oldBytes, newBytes: fileSize(dest), action: .shrunk))
            } else {
                report.items.append(ItemReport(name: name, kind: .movie, oldBytes: oldBytes, newBytes: oldBytes, action: .kept(reason: "no safe gain")))
            }
            context.progress(.item(done: i + 1, total: movies.count, label: "movie"))
        }
        try package.save()

        // Rebuild with the original order and storage, then check before handing it over.
        context.progress(.stage("Saving"))
        let rebuilt = entries.map { e -> ZipEntry in var c = e; c.name = renamed[e.name] ?? e.name; return c }
        var keep = false
        defer { if !keep { try? fm.removeItem(at: output) } }
        try ZipArchive.create(from: root, entries: rebuilt, to: output, isCancelled: context.isCancelled)
        try ZipArchive.verify(output, isCancelled: context.isCancelled)
        let fresh = problems(root: root, names: rebuilt.map(\.name).filter { !$0.hasSuffix("/") }).subtracting(problemsBefore)
        guard fresh.isEmpty else { throw SlimError.checkFailed(fresh.sorted().prefix(5).joined(separator: "; ")) }
        keep = true
        return report
    }

    /// Everything that would make PowerPoint complain: XML that does not parse, relationships that point
    /// at missing files, files whose type is not declared. Run before and after, so that only problems
    /// Slim introduced stop the job.
    static func problems(root: URL, names: [String]) -> Set<String> {
        var out: Set<String> = []
        let fm = FileManager.default
        for name in names where ["xml", "rels", "vml"].contains((name as NSString).pathExtension.lowercased()) {
            if (try? XMLDocument(contentsOf: root.appendingPathComponent(name))) == nil { out.insert("does not parse: \(name)") }
        }
        guard let package = try? PPTXPackage(root: root) else { return out.union(["not a PowerPoint package"]) }
        for part in package.partsWithRelationships() + [""] {
            for r in package.relationships(of: part) {
                if let target = r.target, !fm.fileExists(atPath: root.appendingPathComponent(target).path) {
                    out.insert("missing target of \(part.isEmpty ? "package" : part): \(target)")
                }
            }
        }
        let types = (try? String(contentsOf: root.appendingPathComponent(PPTXPackage.contentTypesPath), encoding: .utf8)) ?? ""
        func values(_ pattern: String) -> Set<String> {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
            return Set(re.matches(in: types, range: NSRange(types.startIndex..., in: types)).compactMap {
                Range($0.range(at: 1), in: types).map { PPTXPackage.xmlUnescape(String(types[$0])).lowercased() }
            })
        }
        let defaults = values("<Default\\b[^>]*\\bExtension\\s*=\\s*[\"']([^\"']*)[\"']")
        let overrides = values("<Override\\b[^>]*\\bPartName\\s*=\\s*[\"']([^\"']*)[\"']")
        for name in names where name != PPTXPackage.contentTypesPath {
            let ext = (name as NSString).pathExtension.lowercased()
            if !defaults.contains(ext) && !overrides.contains("/" + name.lowercased()) { out.insert("type not declared: \(name)") }
        }
        return out
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
    }
}

/// A value several threads may change.
final class Locked<T>: @unchecked Sendable {
    private var stored: T
    private let lock = NSLock()
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    @discardableResult
    func update<R>(_ change: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return change(&stored) }
}
