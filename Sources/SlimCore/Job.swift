import Foundation

public enum FileKind: Sendable, Equatable {
    case pptx, keynote, pdf

    /// Decided by the file extension, ignoring case.
    public static func detect(_ url: URL) -> FileKind? {
        switch url.pathExtension.lowercased() {
        case "pptx": return .pptx
        case "key": return .keynote
        case "pdf": return .pdf
        default: return nil
        }
    }
}

public enum ItemKind: Sendable, Equatable { case picture, movie }

public enum ItemAction: Sendable, Equatable {
    case shrunk
    case kept(reason: String)
}

public struct ItemReport: Sendable, Equatable {
    public let name: String
    public let kind: ItemKind
    public let oldBytes: Int64
    public let newBytes: Int64
    public let action: ItemAction
    public init(name: String, kind: ItemKind, oldBytes: Int64, newBytes: Int64, action: ItemAction) {
        self.name = name; self.kind = kind; self.oldBytes = oldBytes; self.newBytes = newBytes; self.action = action
    }
}

public struct Report: Sendable, Equatable {
    public var items: [ItemReport]
    /// True when the file was recognised as one Slim already made, so nothing was written.
    public var alreadySmall: Bool
    public init(items: [ItemReport] = [], alreadySmall: Bool = false) { self.items = items; self.alreadySmall = alreadySmall }

    public func saved(_ kind: ItemKind) -> Int64 {
        items.filter { $0.kind == kind && $0.action == .shrunk }.reduce(0) { $0 + ($1.oldBytes - $1.newBytes) }
    }

    /// A few plain sentences for the row's detail view.
    public func plainSummary() -> [String] {
        guard !items.isEmpty else { return ["No pictures or movies to make smaller"] }
        var lines: [String] = []
        for (kind, word) in [(ItemKind.picture, "pictures"), (ItemKind.movie, "movies")] {
            let all = items.filter { $0.kind == kind }
            guard !all.isEmpty else { continue }
            let shrunk = all.filter { $0.action == .shrunk }.count
            lines.append("\(shrunk) of \(all.count) \(word) made smaller, saved \(ByteFormat.string(saved(kind)))")
        }
        var reasons: [String: Int] = [:]
        var order: [String] = []
        for item in items {
            if case .kept(let reason) = item.action {
                if reasons[reason] == nil { order.append(reason) }
                reasons[reason, default: 0] += 1
            }
        }
        if !order.isEmpty {
            let kept = reasons.values.reduce(0, +)
            let detail = order.map { reasons[$0]! == kept && order.count == 1 ? $0 : "\($0): \(reasons[$0]!)" }.joined(separator: ", ")
            lines.append("Left as it was: \(kept) (\(detail))")
        }
        return lines
    }
}

public enum JobResult: Sendable, Equatable {
    case written(output: URL, oldBytes: Int64, newBytes: Int64, report: Report)
    case alreadySmall(oldBytes: Int64)
}

public enum SlimError: Error, Equatable, Sendable {
    case unsupported
    case passwordProtected
    case signedPDF
    case damaged
    case cannotDownload
    case oldKeynote
    case notEnoughDiskSpace(needed: Int64)
    case cannotWrite(folder: URL)
    case checkFailed(String)
    case qualityNotMet
    case toolFailed(String)
    case cancelled

    /// One short sentence for the person using the app. Technical detail stays in the associated value.
    public var plainMessage: String {
        switch self {
        case .unsupported: return "Slim can only shrink PDF, Keynote and PowerPoint files."
        case .passwordProtected: return "This file is locked with a password."
        case .signedPDF: return "This PDF is digitally signed. Shrinking would break the signature."
        case .damaged: return "This file looks damaged and could not be read."
        case .cannotDownload: return "This file is in the cloud and could not be downloaded. Check your internet connection."
        case .oldKeynote: return "Slim cannot read this Keynote file. Save it again in Keynote, then try once more."
        case .notEnoughDiskSpace(let needed): return "Not enough free disk space. About \(ByteFormat.string(needed)) is needed."
        case .cannotWrite: return "The copy could not be saved in this folder."
        case .checkFailed: return "The smaller copy did not pass the safety check, so it was not kept."
        case .qualityNotMet: return "This file could not be made smaller without visible loss."
        case .toolFailed: return "A built-in tool failed. Your original is untouched."
        case .cancelled: return "Stopped."
        }
    }
}

public enum ProgressEvent: Sendable, Equatable {
    case stage(String)
    case item(done: Int, total: Int, label: String)
}

/// What every file-type handler is given.
public struct HandlerContext: Sendable {
    public let level: Level
    public let tools: Tools
    public let workFolder: URL
    public let progress: @Sendable (ProgressEvent) -> Void
    public let isCancelled: @Sendable () -> Bool
    public init(level: Level, tools: Tools, workFolder: URL,
                progress: @escaping @Sendable (ProgressEvent) -> Void = { _ in },
                isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.level = level; self.tools = tools; self.workFolder = workFolder
        self.progress = progress; self.isCancelled = isCancelled
    }
    public func checkCancelled() throws { if isCancelled() { throw SlimError.cancelled } }
}

public enum ByteFormat {
    /// Decimal units, like Finder: "410 KB", "4.8 MB", "924 MB", "1.3 GB".
    public static func string(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b < 999_500 { return "\(Int((b / 1000).rounded())) KB" }
        if b < 999_500_000 {
            let mb = b / 1_000_000
            return mb < 9.95 ? oneDecimal(mb) + " MB" : "\(Int(mb.rounded())) MB"
        }
        return oneDecimal(b / 1_000_000_000) + " GB"
    }

    /// One decimal, halves rounded up, and no ".0": 1.25 gives "1.3", 3.0 gives "3".
    private static func oneDecimal(_ v: Double) -> String {
        let tenths = Int((v * 10).rounded())
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
    }

    public static func percentSaved(old: Int64, new: Int64) -> String {
        guard old > 0 else { return "0 %" }
        let p = Int((Double(old - new) / Double(old) * 100).rounded())
        return "-\(p) %"
    }
}
