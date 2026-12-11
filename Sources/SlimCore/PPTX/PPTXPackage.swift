import CoreGraphics
import Foundation

/// An unpacked PowerPoint file. Only relationship files and the content-type list are ever rewritten,
/// and those by exact text replacement, so every other byte of the package stays as PowerPoint wrote it.
public struct PPTXPackage {
    public struct Relationship: Sendable, Equatable {
        public let id: String
        public let type: String
        /// Package path of the target ("ppt/media/image1.png"), nil for links that point outside the file.
        public let target: String?
    }

    public let root: URL
    public let slideSizeEMU: CGSize
    /// Relationship file path -> its text.
    private var relsText: [String: String] = [:]
    private var contentTypes: String
    private var changedRels: Set<String> = []
    private var contentTypesChanged = false

    static let contentTypesPath = "[Content_Types].xml"

    public init(root: URL) throws {
        self.root = root
        let fm = FileManager.default
        guard let types = try? String(contentsOf: root.appendingPathComponent(Self.contentTypesPath), encoding: .utf8),
              types.contains("</Types>"),
              let presentation = try? XMLDocument(contentsOf: root.appendingPathComponent("ppt/presentation.xml")),
              let top = presentation.rootElement() else { throw SlimError.damaged }
        contentTypes = types

        var size = CGSize(width: 9_144_000, height: 6_858_000)      // PowerPoint's default 4:3 slide
        for child in top.children ?? [] {
            guard let e = child as? XMLElement, e.localName == "sldSz",
                  let cx = Double(e.attribute(forName: "cx")?.stringValue ?? ""), let cy = Double(e.attribute(forName: "cy")?.stringValue ?? ""),
                  cx > 0, cy > 0 else { continue }
            size = CGSize(width: cx, height: cy)
        }
        slideSizeEMU = size

        let rootPath = root.standardizedFileURL.path
        if let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker where url.pathExtension == "rels" && url.deletingLastPathComponent().lastPathComponent == "_rels" {
                let full = url.standardizedFileURL.path
                guard full.hasPrefix(rootPath + "/"), let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                relsText[String(full.dropFirst(rootPath.count + 1))] = text
            }
        }
    }

    /// Package paths of every file in ppt/media, sorted.
    public func mediaFiles() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("ppt/media").path)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map { "ppt/media/" + $0 }
    }

    /// Parts (slides, layouts, masters, ...) that have a relationship file, sorted.
    public func partsWithRelationships() -> [String] {
        relsText.keys.map(Self.part(ofRels:)).filter { !$0.isEmpty }.sorted()
    }

    public func relationships(of part: String) -> [Relationship] {
        guard let text = relsText[Self.relsPath(of: part)] else { return [] }
        return Self.scan(text).map { r in
            Relationship(id: r.id, type: r.type, target: r.external ? nil : Self.resolve(r.rawTarget, from: part))
        }
    }

    /// Renames a media file and repoints everything that refers to it. If `new` is taken, a free name
    /// with the same extension is used. Returns the name that was used.
    @discardableResult
    public mutating func renameMedia(_ old: String, to new: String) throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.appendingPathComponent(old).path) else {
            throw SlimError.checkFailed("media file \(old) is not in the package")
        }
        if old == new { return old }
        let ext = (new as NSString).pathExtension
        let stem = ((new as NSString).deletingPathExtension as NSString).lastPathComponent
        let folder = (new as NSString).deletingLastPathComponent
        var final = new
        var n = 2
        while fm.fileExists(atPath: root.appendingPathComponent(final).path) {
            final = "\(folder)/\(stem)_\(n).\(ext)"
            n += 1
        }
        try fm.moveItem(at: root.appendingPathComponent(old), to: root.appendingPathComponent(final))

        let newName = (final as NSString).lastPathComponent
        let encoded = Self.xmlEscape(newName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? newName)
        for (path, text) in relsText {
            let part = Self.part(ofRels: path)
            var out = text
            // Replace from the end so earlier ranges stay valid.
            for r in Self.scan(text).reversed() where !r.external && Self.resolve(r.rawTarget, from: part) == old {
                let raw = r.rawTarget
                let prefix = raw.range(of: "/", options: .backwards).map { String(raw[..<$0.upperBound]) } ?? ""
                out.replaceSubrange(r.targetRange, with: prefix + encoded)
            }
            if out != text { relsText[path] = out; changedRels.insert(path) }
        }
        try updateContentTypes(old: old, new: final)
        return final
    }

    /// Writes the relationship files and the content-type list, but only those that changed.
    public func save() throws {
        for path in changedRels {
            try Data((relsText[path] ?? "").utf8).write(to: root.appendingPathComponent(path), options: .atomic)
        }
        if contentTypesChanged {
            try Data(contentTypes.utf8).write(to: root.appendingPathComponent(Self.contentTypesPath), options: .atomic)
        }
    }

    // MARK: Content types

    static func contentType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "tif", "tiff": return "image/tiff"
        case "gif": return "image/gif"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return "application/octet-stream"
        }
    }

    private mutating func updateContentTypes(old: String, new: String) throws {
        let ext = (new as NSString).pathExtension
        var text = contentTypes
        // A part listed by name keeps being listed by name.
        let override = try NSRegularExpression(pattern: "<Override\\b[^>]*\\bPartName\\s*=\\s*[\"']/" + NSRegularExpression.escapedPattern(for: Self.xmlEscape(old)) + "[\"'][^>]*>")
        if let m = override.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range, in: text) {
            text.replaceSubrange(r, with: "<Override PartName=\"/\(Self.xmlEscape(new))\" ContentType=\"\(Self.contentType(forExtension: ext))\"/>")
        }
        let known = try NSRegularExpression(pattern: "<Default\\b[^>]*\\bExtension\\s*=\\s*[\"']" + NSRegularExpression.escapedPattern(for: ext) + "[\"']", options: .caseInsensitive)
        if !ext.isEmpty, known.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil {
            guard let end = text.range(of: "</Types>", options: .backwards) else { throw SlimError.damaged }
            text.insert(contentsOf: "<Default Extension=\"\(ext)\" ContentType=\"\(Self.contentType(forExtension: ext))\"/>", at: end.lowerBound)
        }
        if text != contentTypes { contentTypes = text; contentTypesChanged = true }
    }

    // MARK: Relationship files

    private struct RawRelationship {
        let id: String
        let type: String
        let rawTarget: String
        let external: Bool
        /// Where the Target value sits in the file text (without its quotes).
        let targetRange: Range<String.Index>
    }

    private static let elementPattern = try! NSRegularExpression(pattern: "<Relationship(?:\\s+[\\w:.-]+\\s*=\\s*(?:\"[^\"]*\"|'[^']*'))*\\s*/?>")
    private static let attributePattern = try! NSRegularExpression(pattern: "([\\w:.-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")

    private static func scan(_ text: String) -> [RawRelationship] {
        var out: [RawRelationship] = []
        for element in elementPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            var id = "", type = "", mode = ""
            var target: (String, Range<String.Index>)?
            for a in attributePattern.matches(in: text, range: element.range) {
                guard let nameRange = Range(a.range(at: 1), in: text),
                      let valueRange = Range(a.range(at: 2), in: text) ?? Range(a.range(at: 3), in: text) else { continue }
                let value = String(text[valueRange])
                switch text[nameRange] {
                case "Id": id = value
                case "Type": type = value
                case "TargetMode": mode = value
                case "Target": target = (value, valueRange)
                default: break
                }
            }
            if let target { out.append(RawRelationship(id: id, type: type, rawTarget: target.0, external: mode == "External", targetRange: target.1)) }
        }
        return out
    }

    static func relsPath(of part: String) -> String {
        let dir = (part as NSString).deletingLastPathComponent, name = (part as NSString).lastPathComponent
        return (dir.isEmpty ? "" : dir + "/") + "_rels/" + name + ".rels"
    }

    /// "ppt/slides/_rels/slide1.xml.rels" -> "ppt/slides/slide1.xml". The package's own "_rels/.rels" gives "".
    static func part(ofRels path: String) -> String {
        let relsDir = (path as NSString).deletingLastPathComponent                 // ".../_rels"
        let dir = (relsDir as NSString).deletingLastPathComponent
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        if name.isEmpty { return "" }
        return (dir.isEmpty ? "" : dir + "/") + name
    }

    /// Turns a Target as written in the file into a package path. nil when it climbs out of the package.
    static func resolve(_ rawTarget: String, from part: String) -> String? {
        let unescaped = xmlUnescape(rawTarget)
        let target = unescaped.removingPercentEncoding ?? unescaped
        var parts: [Substring] = target.hasPrefix("/") ? [] : (part as NSString).deletingLastPathComponent.split(separator: "/")[...].map { $0 }
        for piece in target.split(separator: "/") {
            switch piece {
            case ".": continue
            case "..": if parts.isEmpty { return nil } else { parts.removeLast() }
            default: parts.append(piece)
            }
        }
        return parts.joined(separator: "/")
    }

    static func xmlUnescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        return s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
