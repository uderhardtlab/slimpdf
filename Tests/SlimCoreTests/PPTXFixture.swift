import Foundation
@testable import SlimCore

/// Builds a small but valid PowerPoint package folder for tests.
final class PPTXFixture {
    static let ns = #"xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main""#
    static let imageType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
    static let videoType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/video"
    static let mediaType = "http://schemas.microsoft.com/office/2007/relationships/media"
    static let linkType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink"

    let t = TempDir("pptx")
    var root: URL { t.url.appendingPathComponent("pkg") }
    private(set) var entryOrder: [String] = []

    init(slideSize: (Int, Int) = (12_192_000, 6_858_000), extraDefaults: String = "") {
        write("[Content_Types].xml", #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\#n<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="png" ContentType="image/png"/><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>\#(extraDefaults)<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/></Types>"#)
        write("_rels/.rels", rels([("rId1", "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument", "ppt/presentation.xml", false)]))
        write("ppt/presentation.xml", #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\#n<p:presentation \#(Self.ns)><p:sldSz cx="\#(slideSize.0)" cy="\#(slideSize.1)"/></p:presentation>"#)
    }

    @discardableResult
    func write(_ path: String, _ text: String) -> URL { write(path, Data(text.utf8)) }

    @discardableResult
    func write(_ path: String, _ data: Data) -> URL {
        let u = root.appendingPathComponent(path)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: u)
        if !entryOrder.contains(path) { entryOrder.append(path) }
        return u
    }

    func rels(_ items: [(id: String, type: String, target: String, external: Bool)]) -> String {
        let body = items.map { #"<Relationship Id="\#($0.id)" Type="\#($0.type)" Target="\#($0.target)"\#($0.external ? #" TargetMode="External""# : "")/>"# }.joined()
        return #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\#n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\#(body)</Relationships>"#
    }

    /// A slide-like part (slide, layout or master) with its relationships.
    func addPart(_ path: String, shapes: String, background: String = "", timing: String = "",
                 rels items: [(id: String, type: String, target: String, external: Bool)] = []) {
        write(path, #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\#n<p:sld \#(Self.ns)><p:cSld>\#(background)<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>\#(shapes)</p:spTree></p:cSld>\#(timing)</p:sld>"#)
        let name = (path as NSString).lastPathComponent, dir = (path as NSString).deletingLastPathComponent
        write("\(dir)/_rels/\(name).rels", rels(items))
    }

    func addSlide(_ n: Int = 1, shapes: String, background: String = "", timing: String = "", images: [String: String]) {
        addPart("ppt/slides/slide\(n).xml", shapes: shapes, background: background, timing: timing,
                rels: images.sorted { $0.key < $1.key }.map { ($0.key, Self.imageType, "../media/\($0.value)", false) })
    }

    static func pic(id: Int = 2, rId: String = "rId1", cx: Int, cy: Int, crop: String = "", stretch: String = "<a:fillRect/>", extra: String = "") -> String {
        #"<p:pic><p:nvPicPr><p:cNvPr id="\#(id)" name="P"/><p:cNvPicPr/><p:nvPr>\#(extra)</p:nvPr></p:nvPicPr><p:blipFill><a:blip r:embed="\#(rId)"/>\#(crop)<a:stretch>\#(stretch)</a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\#(cx)" cy="\#(cy)"/></a:xfrm></p:spPr></p:pic>"#
    }

    static func group(id: Int = 50, ext: (Int, Int), chExt: (Int, Int), _ children: String) -> String {
        #"<p:grpSp><p:nvGrpSpPr><p:cNvPr id="\#(id)" name="G"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\#(ext.0)" cy="\#(ext.1)"/><a:chOff x="0" y="0"/><a:chExt cx="\#(chExt.0)" cy="\#(chExt.1)"/></a:xfrm></p:grpSpPr>\#(children)</p:grpSp>"#
    }
}
