import CoreGraphics
import Foundation

/// Works out how many pixels each picture in a PowerPoint file really needs, from the size it is shown at.
public enum PPTXGeometry {
    /// English Metric Units per inch, PowerPoint's unit of length.
    static let emuPerInch = 914_400.0

    /// The largest needed pixel size per media file over every slide, layout, master and other part.
    /// A media file whose use cannot be worked out gets the size of the whole slide.
    public static func neededPixels(package: PPTXPackage, ppi: Double) -> [String: CGSize] {
        let media = Set(package.mediaFiles())
        let slide = package.slideSizeEMU
        var need: [String: CGSize] = [:]            // in EMU
        func record(_ path: String, _ size: CGSize?) {
            let s = size ?? slide
            let old = need[path] ?? .zero
            need[path] = CGSize(width: max(old.width, s.width), height: max(old.height, s.height))
        }

        for part in package.partsWithRelationships() {
            var targets: [String: String] = [:]     // relationship id -> media path
            for r in package.relationships(of: part) {
                if let t = r.target, media.contains(t) { targets[r.id] = t }
            }
            guard !targets.isEmpty else { continue }
            var seen: Set<String> = []
            if let doc = try? XMLDocument(contentsOf: package.root.appendingPathComponent(part)), let top = doc.rootElement() {
                let scanner = PartScanner(targets: targets, grow: growFactors(top), fullScreen: fullScreenShapes(top))
                scanner.visit(top, sx: 1, sy: 1, zoom: 1)
                for use in scanner.uses { record(use.media, use.size); seen.insert(use.media) }
            }
            // Referenced by this part but not found in a shape we understand.
            for path in Set(targets.values).subtracting(seen) { record(path, nil) }
        }
        for path in media where need[path] == nil { record(path, nil) }

        return need.mapValues { emu in
            CGSize(width: max(1, (emu.width / emuPerInch * ppi - 1e-6).rounded(.up)),
                   height: max(1, (emu.height / emuPerInch * ppi - 1e-6).rounded(.up)))
        }
    }

    /// Shape id -> how much a "grow" animation enlarges it (only factors above 1).
    private static func growFactors(_ top: XMLElement) -> [String: Double] {
        var out: [String: Double] = [:]
        func walk(_ e: XMLElement) {
            if e.localName == "animScale" {
                var id: String?
                var factor = 1.0
                func inner(_ x: XMLElement) {
                    if x.localName == "spTgt" { id = x.attribute(forName: "spid")?.stringValue }
                    if x.localName == "by" || x.localName == "to" {
                        for key in ["x", "y"] {
                            if let v = Double(x.attribute(forName: key)?.stringValue ?? "") { factor = max(factor, v / 100_000) }
                        }
                    }
                    for c in x.children ?? [] { if let ce = c as? XMLElement { inner(ce) } }
                }
                inner(e)
                if let id, factor > 1 { out[id] = max(out[id] ?? 1, factor) }
                return
            }
            for c in e.children ?? [] { if let ce = c as? XMLElement { walk(ce) } }
        }
        walk(top)
        return out
    }

    /// Ids of the shapes whose movie is set to play full screen.
    private static func fullScreenShapes(_ top: XMLElement) -> Set<String> {
        var out: Set<String> = []
        func walk(_ e: XMLElement) {
            if e.localName == "video", ["1", "true"].contains(e.attribute(forName: "fullScrn")?.stringValue ?? "") {
                func inner(_ x: XMLElement) {
                    if x.localName == "spTgt", let id = x.attribute(forName: "spid")?.stringValue { out.insert(id) }
                    for c in x.children ?? [] { if let ce = c as? XMLElement { inner(ce) } }
                }
                inner(e)
                return
            }
            for c in e.children ?? [] { if let ce = c as? XMLElement { walk(ce) } }
        }
        walk(top)
        return out
    }

    private final class PartScanner {
        struct Use { let media: String; let size: CGSize? }
        let targets: [String: String]
        let grow: [String: Double]
        let fullScreen: Set<String>
        var uses: [Use] = []
        private static let shapes: Set<String> = ["pic", "sp", "cxnSp", "graphicFrame", "grpSp"]

        init(targets: [String: String], grow: [String: Double], fullScreen: Set<String>) {
            self.targets = targets; self.grow = grow; self.fullScreen = fullScreen
        }

        func visit(_ e: XMLElement, sx: Double, sy: Double, zoom: Double) {
            switch e.localName ?? "" {
            case "grpSp":
                let z = zoom * (grow[shapeID(e)] ?? 1)
                var cx = sx, cy = sy
                if let props = child(e, "grpSpPr") {
                    if let xfrm = child(props, "xfrm"), let ext = size(child(xfrm, "ext")), let inner = size(child(xfrm, "chExt")),
                       inner.width > 0, inner.height > 0 {
                        cx *= ext.width / inner.width; cy *= ext.height / inner.height
                    }
                    collect(props, size: nil, sx: sx, sy: sy, zoom: z)       // a picture fill on the group itself
                }
                for c in elements(e) where c.localName != "grpSpPr" { visit(c, sx: cx, sy: cy, zoom: z) }
            case "pic", "sp", "cxnSp", "graphicFrame":
                let z = zoom * (grow[shapeID(e)] ?? 1)
                let xfrm = e.localName == "graphicFrame" ? child(e, "xfrm") : child(e, "spPr").flatMap { child($0, "xfrm") }
                var shown = size(xfrm.flatMap { child($0, "ext") }).map { CGSize(width: $0.width * sx * z, height: $0.height * sy * z) }
                if fullScreen.contains(shapeID(e)) { shown = nil }        // plays over the whole slide
                collect(e, size: shown, sx: sx, sy: sy, zoom: z)
            case "bg":
                collect(e, size: nil, sx: sx, sy: sy, zoom: zoom)             // a background covers the slide
            default:
                for c in elements(e) { visit(c, sx: sx, sy: sy, zoom: zoom) }
            }
        }

        /// Records every media reference under `node` at `size`. Nested shapes are measured on their own.
        private func collect(_ node: XMLElement, size: CGSize?, sx: Double, sy: Double, zoom: Double) {
            note(node, size)
            for c in elements(node) {
                if Self.shapes.contains(c.localName ?? "") { visit(c, sx: sx, sy: sy, zoom: zoom) }
                else if c.localName == "blipFill" { fill(c, size) }
                else { collect(c, size: size, sx: sx, sy: sy, zoom: zoom) }
            }
        }

        /// A picture fill: the picture may be cropped, which means more of it is needed than the frame shows.
        private func fill(_ fill: XMLElement, _ size: CGSize?) {
            var need = size
            if child(fill, "tile") != nil { need = nil }        // repeated at its own size: cannot tell
            if let crop = child(fill, "srcRect"), let s = need {
                func part(_ name: String) -> Double { (Double(crop.attribute(forName: name)?.stringValue ?? "") ?? 0) / 100_000 }
                need = CGSize(width: s.width / max(0.05, 1 - part("l") - part("r")),
                              height: s.height / max(0.05, 1 - part("t") - part("b")))
            }
            func all(_ e: XMLElement) { note(e, need); for c in elements(e) { all(c) } }
            all(fill)
        }

        /// Any attribute whose value is one of this part's media relationship ids counts as a use.
        private func note(_ e: XMLElement, _ size: CGSize?) {
            for a in e.attributes ?? [] {
                guard let name = a.localName, name == "embed" || name == "link" || name == "id" || name == "pict",
                      let value = a.stringValue, let media = targets[value] else { continue }
                uses.append(Use(media: media, size: size))
            }
        }

        private func elements(_ e: XMLElement) -> [XMLElement] { (e.children ?? []).compactMap { $0 as? XMLElement } }
        private func child(_ e: XMLElement, _ name: String) -> XMLElement? { elements(e).first { $0.localName == name } }
        private func size(_ ext: XMLElement?) -> CGSize? {
            guard let ext, let cx = Double(ext.attribute(forName: "cx")?.stringValue ?? ""), let cy = Double(ext.attribute(forName: "cy")?.stringValue ?? ""),
                  cx > 0, cy > 0 else { return nil }
            return CGSize(width: cx, height: cy)
        }
        private func shapeID(_ e: XMLElement) -> String {
            for c in elements(e) where (c.localName ?? "").hasPrefix("nv") {
                if let id = child(c, "cNvPr")?.attribute(forName: "id")?.stringValue { return id }
            }
            return ""
        }
    }
}
