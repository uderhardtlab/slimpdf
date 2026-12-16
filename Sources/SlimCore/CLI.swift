import CoreGraphics
import Foundation

/// The command-line tool, kept here so it can be tested.
public enum SlimCLI {
    static let usage = """
    slim shrink [--level gentle|balanced|strong|smallest] [--out <folder>] <file>...
    slim compare-folders <folder a> <folder b>
    """

    /// Returns the exit code: 0 all fine, 1 a file failed, 2 wrong usage.
    public static func run(_ args: [String], tools: Tools, out: (String) -> Void = { print($0) },
                           shrink: ShrinkFunction = { try Shrinker.shrink($0, options: $1, tools: $2, progress: $3, isCancelled: $4) }) -> Int32 {
        guard let command = args.first else { out(usage); return 2 }
        var rest = Array(args.dropFirst())
        switch command {
        case "shrink":
            var options = ShrinkOptions()
            var files: [String] = []
            while !rest.isEmpty {
                let a = rest.removeFirst()
                switch a {
                case "--level":
                    guard !rest.isEmpty, let level = Level(rawValue: rest.removeFirst()) else { out(usage); return 2 }
                    options.level = level
                case "--out":
                    guard !rest.isEmpty else { out(usage); return 2 }
                    options.outputFolder = URL(fileURLWithPath: rest.removeFirst())
                default: files.append(a)
                }
            }
            guard !files.isEmpty else { out(usage); return 2 }
            var failed = false
            for file in files {
                let url = URL(fileURLWithPath: file)
                let name = url.lastPathComponent
                do {
                    switch try shrink(url, options, tools, { _ in }, { false }) {
                    case .written(_, let old, let new, _):
                        out("\(name)  \(ByteFormat.string(old)) → \(ByteFormat.string(new))  \(ByteFormat.percentSaved(old: old, new: new))")
                    case .alreadySmall:
                        out("\(name)  already small, no copy made")
                    }
                } catch let error as SlimError {
                    failed = true
                    out("\(name)  \(error.plainMessage)")
                } catch {
                    failed = true
                    out("\(name)  \(error.localizedDescription)")
                }
            }
            return failed ? 1 : 0
        case "compare-folders":
            guard rest.count == 2 else { out(usage); return 2 }
            for line in compareFolders(URL(fileURLWithPath: rest[0]), URL(fileURLWithPath: rest[1])) { out(line) }
            return 0
        default:
            out(usage)
            return 2
        }
    }

    /// Compares pictures of the same name in two folders. One line each, the least alike first.
    static func compareFolders(_ a: URL, _ b: URL) -> [String] {
        let kinds: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff"]
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: a.path)) ?? [])
            .filter { kinds.contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
        var scored: [(String, Similarity)] = [], missing: [String] = []
        for name in names {
            guard let da = try? Data(contentsOf: a.appendingPathComponent(name)), let ia = ImageCodec.decode(da) else { continue }
            guard let db = try? Data(contentsOf: b.appendingPathComponent(name)), var ib = ImageCodec.decode(db) else { missing.append(name); continue }
            if ib.width != ia.width || ib.height != ia.height,
               let fitted = ImageShrinker.render(ib, size: CGSize(width: ia.width, height: ia.height), keepAlpha: false) { ib = fitted }
            guard ib.width == ia.width, ib.height == ia.height else { missing.append(name); continue }
            scored.append((name, QualityGuard.compare(ia, ib)))
        }
        scored.sort { $0.1.worst != $1.1.worst ? $0.1.worst < $1.1.worst : $0.0 < $1.0 }
        return scored.map { "\($0.0)  mean \(String(format: "%.4f", $0.1.mean))  worst \(String(format: "%.4f", $0.1.worst))" }
            + missing.map { "\($0)  missing in the second folder" }
    }
}
