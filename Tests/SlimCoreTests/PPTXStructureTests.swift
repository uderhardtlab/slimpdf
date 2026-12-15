import CoreGraphics
import Foundation
import Testing
@testable import SlimCore

@Suite struct PPTXGeometryTests {
    private func need(_ f: PPTXFixture, _ media: String = "ppt/media/image1.png", ppi: Double = 220) throws -> CGSize {
        let sizes = PPTXGeometry.neededPixels(package: try PPTXPackage(root: f.root), ppi: ppi)
        return try #require(sizes[media])
    }
    /// The whole 13.33 x 7.5 inch slide at 220 pixels per inch.
    let slide220 = CGSize(width: 2934, height: 1650)

    @Test func testSimplePicture() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.addSlide(shapes: PPTXFixture.pic(cx: 9_144_000, cy: 6_858_000), images: ["rId1": "image1.png"])
        #expect(try need(f) == CGSize(width: 2200, height: 1650))
        #expect(try need(f, ppi: 150) == CGSize(width: 1500, height: 1125))
    }

    @Test func testSlideSizeIsRead() throws {
        let f = PPTXFixture(slideSize: (9_144_000, 6_858_000))
        #expect(try PPTXPackage(root: f.root).slideSizeEMU == CGSize(width: 9_144_000, height: 6_858_000))
    }

    @Test func testCropEnlargesNeed() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.addSlide(shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400, crop: #"<a:srcRect l="25000" r="25000"/>"#), images: ["rId1": "image1.png"])
        #expect(try need(f) == CGSize(width: 440, height: 220))
        let g = PPTXFixture()
        g.write("ppt/media/image1.png", Data([1]))
        g.addSlide(shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400, crop: #"<a:srcRect t="50000" b="25000"/>"#), images: ["rId1": "image1.png"])
        #expect(try need(g) == CGSize(width: 220, height: 880))
    }

    @Test func testGroupScale() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        // The group shows its children at twice their stated width and three times their height.
        f.addSlide(shapes: PPTXFixture.group(ext: (2_000_000, 3_000_000), chExt: (1_000_000, 1_000_000), PPTXFixture.pic(cx: 914_400, cy: 914_400)),
                   images: ["rId1": "image1.png"])
        #expect(try need(f) == CGSize(width: 440, height: 660))
    }

    @Test func testNestedGroupsMultiply() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        let inner = PPTXFixture.group(id: 51, ext: (2_000_000, 2_000_000), chExt: (1_000_000, 1_000_000), PPTXFixture.pic(cx: 914_400, cy: 914_400))
        f.addSlide(shapes: PPTXFixture.group(ext: (3_000_000, 3_000_000), chExt: (1_000_000, 1_000_000), inner), images: ["rId1": "image1.png"])
        #expect(try need(f) == CGSize(width: 1320, height: 1320))
    }

    @Test func testUsedTwiceTakesLarger() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.addSlide(1, shapes: PPTXFixture.pic(cx: 914_400, cy: 1_828_800), images: ["rId1": "image1.png"])
        f.addSlide(2, shapes: PPTXFixture.pic(rId: "rId7", cx: 2_743_200, cy: 914_400), images: ["rId7": "image1.png"])
        #expect(try need(f) == CGSize(width: 660, height: 440))
    }

    @Test func testUnresolvableFallsBackToSlideSize() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        // A placeholder picture takes its position from the layout: no size on the slide itself.
        let noSize = #"<p:pic><p:nvPicPr><p:cNvPr id="2" name="P"/><p:cNvPicPr/><p:nvPr><p:ph type="pic"/></p:nvPr></p:nvPicPr><p:blipFill><a:blip r:embed="rId1"/></p:blipFill><p:spPr/></p:pic>"#
        f.addSlide(shapes: noSize, images: ["rId1": "image1.png"])
        #expect(try need(f) == slide220)
    }

    @Test func testReferencedButNeverDrawnGetsSlideSize() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.addSlide(shapes: "", images: ["rId1": "image1.png"])
        #expect(try need(f) == slide220)
    }

    @Test func testMediaWithoutAnyRelationshipGetsSlideSize() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.write("ppt/media/orphan.png", Data([1]))
        f.addSlide(shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400), images: ["rId1": "image1.png"])
        #expect(try need(f, "ppt/media/orphan.png") == slide220)
        #expect(try need(f) == CGSize(width: 220, height: 220))
    }

    @Test func testBackgroundFillUsesSlideSize() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.addSlide(shapes: "", background: #"<p:bg><p:bgPr><a:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></p:bgPr></p:bg>"#,
                   images: ["rId1": "image1.png"])
        #expect(try need(f) == slide220)
    }

    @Test func testShapeFillUsesShapeSize() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        let sp = #"<p:sp><p:nvSpPr><p:cNvPr id="4" name="S"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="1828800" cy="914400"/></a:xfrm><a:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></p:spPr></p:sp>"#
        f.addSlide(shapes: sp, images: ["rId1": "image1.png"])
        #expect(try need(f) == CGSize(width: 440, height: 220))
    }

    @Test func testTiledFillFallsBackToSlideSize() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        let sp = #"<p:sp><p:nvSpPr><p:cNvPr id="4" name="S"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="914400" cy="914400"/></a:xfrm><a:blipFill><a:blip r:embed="rId1"/><a:tile tx="0" ty="0" sx="100000" sy="100000"/></a:blipFill></p:spPr></p:sp>"#
        f.addSlide(shapes: sp, images: ["rId1": "image1.png"])
        #expect(try need(f) == slide220)
    }

    @Test func testGrowAnimationEnlargesNeed() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        let timing = #"<p:timing><p:tnLst><p:par><p:cTn id="1"><p:childTnLst><p:animScale><p:cBhvr><p:cTn id="6" dur="2000"/><p:tgtEl><p:spTgt spid="2"/></p:tgtEl></p:cBhvr><p:by x="250000" y="250000"/></p:animScale></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>"#
        f.addSlide(shapes: PPTXFixture.pic(id: 2, cx: 914_400, cy: 914_400), timing: timing, images: ["rId1": "image1.png"])
        #expect(try need(f) == CGSize(width: 550, height: 550))
    }

    @Test func testFullScreenMovieNeedsTheWholeSlide() throws {
        let f = PPTXFixture()
        f.write("ppt/media/media1.mp4", Data([1]))
        f.write("ppt/media/media2.mp4", Data([1]))
        func video(_ spid: Int, _ extra: String) -> String {
            #"<p:video\#(extra)><p:cMediaNode vol="80000"><p:cTn id="\#(spid + 20)" fill="hold" display="0"/><p:tgtEl><p:spTgt spid="\#(spid)"/></p:tgtEl></p:cMediaNode></p:video>"#
        }
        let timing = #"<p:timing><p:tnLst><p:par><p:cTn id="1"><p:childTnLst>\#(video(2, #" fullScrn="1""#))\#(video(3, ""))</p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>"#
        let shapes = PPTXFixture.pic(id: 2, rId: "rId1", cx: 914_400, cy: 914_400, extra: #"<a:videoFile r:link="rId5"/>"#)
            + PPTXFixture.pic(id: 3, rId: "rId2", cx: 914_400, cy: 914_400, extra: #"<a:videoFile r:link="rId6"/>"#)
        f.write("ppt/media/image1.png", Data([1])); f.write("ppt/media/image2.png", Data([1]))
        f.addPart("ppt/slides/slide1.xml", shapes: shapes, timing: timing, rels: [
            ("rId1", PPTXFixture.imageType, "../media/image1.png", false), ("rId2", PPTXFixture.imageType, "../media/image2.png", false),
            ("rId5", PPTXFixture.videoType, "../media/media1.mp4", false), ("rId6", PPTXFixture.videoType, "../media/media2.mp4", false)])
        // Played full screen: the whole slide. Played in its frame: the frame.
        #expect(try need(f, "ppt/media/media1.mp4") == slide220)
        #expect(try need(f, "ppt/media/image1.png") == slide220)
        #expect(try need(f, "ppt/media/media2.mp4") == CGSize(width: 220, height: 220))
    }

    @Test func testLayoutAndMasterPicturesAreCounted() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.write("ppt/media/logo.png", Data([1]))
        f.addSlide(shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400), images: ["rId1": "image1.png"])
        f.addPart("ppt/slideLayouts/slideLayout1.xml", shapes: PPTXFixture.pic(rId: "rId3", cx: 457_200, cy: 457_200),
                  rels: [("rId3", PPTXFixture.imageType, "../media/logo.png", false)])
        #expect(try need(f, "ppt/media/logo.png") == CGSize(width: 110, height: 110))
    }

    @Test func testMovieAndItsPosterAreBothFound() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.write("ppt/media/media1.mp4", Data([1]))
        let video = #"<a:videoFile r:link="rId8"/><p:extLst><p:ext uri="{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}"><p14:media xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" r:embed="rId9"/></p:ext></p:extLst>"#
        f.addPart("ppt/slides/slide1.xml", shapes: PPTXFixture.pic(cx: 1_828_800, cy: 914_400, extra: video), rels: [
            ("rId1", PPTXFixture.imageType, "../media/image1.png", false),
            ("rId8", PPTXFixture.videoType, "../media/media1.mp4", false),
            ("rId9", PPTXFixture.mediaType, "../media/media1.mp4", false)])
        #expect(try need(f) == CGSize(width: 440, height: 220))
        #expect(try need(f, "ppt/media/media1.mp4") == CGSize(width: 440, height: 220))
    }

    @Test func testCroppedMovieNeedsAsMuchAsItsCroppedPoster() throws {
        // PowerPoint crops a movie like its poster. Half of it shown in a 2 x 1 inch frame takes 4 x 1 inches of movie.
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.write("ppt/media/media1.mp4", Data([1]))
        let video = #"<a:videoFile r:link="rId8"/><p:extLst><p:ext uri="{DAA4B4D4-6D71-4841-9C94-3DE7FCFB9230}"><p14:media xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main" r:embed="rId9"/></p:ext></p:extLst>"#
        f.addPart("ppt/slides/slide1.xml",
                  shapes: PPTXFixture.pic(cx: 1_828_800, cy: 914_400, crop: #"<a:srcRect l="25000" r="25000"/>"#, extra: video), rels: [
            ("rId1", PPTXFixture.imageType, "../media/image1.png", false),
            ("rId8", PPTXFixture.videoType, "../media/media1.mp4", false),
            ("rId9", PPTXFixture.mediaType, "../media/media1.mp4", false)])
        #expect(try need(f, "ppt/media/media1.mp4") == CGSize(width: 880, height: 220))
        // The poster's own crop counts once, not twice.
        #expect(try need(f) == CGSize(width: 880, height: 220))
    }

    @Test func testPictureDrawnLargerThanItsFrameNeedsMore() throws {
        // Negative insets draw the picture beyond the frame; the overhang is cut off.
        func one(crop: String = "", stretch: String) throws -> CGSize {
            let f = PPTXFixture()
            f.write("ppt/media/image1.png", Data([1]))
            f.addSlide(shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400, crop: crop, stretch: stretch), images: ["rId1": "image1.png"])
            return try need(f)
        }
        #expect(try one(stretch: #"<a:fillRect l="-50000" r="-50000" t="-25000"/>"#) == CGSize(width: 440, height: 275))
        // Drawn smaller than the frame: the frame's size is kept, never less.
        #expect(try one(stretch: #"<a:fillRect l="25000" r="25000"/>"#) == CGSize(width: 220, height: 220))
        // Cropped and drawn larger: both count.
        #expect(try one(crop: #"<a:srcRect l="50000"/>"#, stretch: #"<a:fillRect l="-100000"/>"#) == CGSize(width: 880, height: 220))
    }

    @Test func testMovieInAFrameDrawnLargerNeedsMore() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.write("ppt/media/media1.mp4", Data([1]))
        f.addPart("ppt/slides/slide1.xml",
                  shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400, stretch: #"<a:fillRect t="-50000" b="-50000"/>"#, extra: #"<a:videoFile r:link="rId8"/>"#), rels: [
            ("rId1", PPTXFixture.imageType, "../media/image1.png", false),
            ("rId8", PPTXFixture.videoType, "../media/media1.mp4", false)])
        #expect(try need(f, "ppt/media/media1.mp4") == CGSize(width: 220, height: 440))
    }

    @Test func testExternalLinksAreIgnored() throws {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data([1]))
        f.addPart("ppt/slides/slide1.xml", shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400), rels: [
            ("rId1", PPTXFixture.imageType, "../media/image1.png", false),
            ("rId2", PPTXFixture.linkType, "https://example.org/media/image1.png", true),
            ("rId3", PPTXFixture.imageType, "file:///C:/pictures/photo.png", true)])
        let sizes = PPTXGeometry.neededPixels(package: try PPTXPackage(root: f.root), ppi: 220)
        #expect(Set(sizes.keys) == ["ppt/media/image1.png"])
    }
}

@Suite struct PPTXPackageTests {
    private func twoSlideDeck() -> PPTXFixture {
        let f = PPTXFixture()
        f.write("ppt/media/image1.png", Data("picture".utf8))
        f.write("ppt/media/image2.png", Data("other".utf8))
        f.write("ppt/media/media1.avi", Data("movie".utf8))
        f.addSlide(1, shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400), images: ["rId1": "image1.png", "rId2": "image2.png"])
        f.addPart("ppt/slides/slide2.xml", shapes: PPTXFixture.pic(rId: "rId5", cx: 914_400, cy: 914_400), rels: [
            ("rId5", PPTXFixture.imageType, "../media/image1.png", false),
            ("rId8", PPTXFixture.videoType, "../media/media1.avi", false),
            ("rId9", PPTXFixture.mediaType, "/ppt/media/media1.avi", false)])
        return f
    }
    private func text(_ f: PPTXFixture, _ path: String) -> String { try! String(contentsOf: f.root.appendingPathComponent(path), encoding: .utf8) }

    @Test func testMediaFilesAreListedSorted() throws {
        let f = twoSlideDeck(), empty = PPTXFixture()      // keep the fixtures alive: their folders go away with them
        #expect(try PPTXPackage(root: f.root).mediaFiles() == ["ppt/media/image1.png", "ppt/media/image2.png", "ppt/media/media1.avi"])
        #expect(try PPTXPackage(root: empty.root).mediaFiles() == [])
    }

    @Test func testRenameUpdatesEveryRelsFile() throws {
        let f = twoSlideDeck()
        var p = try PPTXPackage(root: f.root)
        #expect(try p.renameMedia("ppt/media/image1.png", to: "ppt/media/image1.jpg") == "ppt/media/image1.jpg")
        try p.save()
        #expect(text(f, "ppt/slides/_rels/slide1.xml.rels").contains(#"Id="rId1" Type="\#(PPTXFixture.imageType)" Target="../media/image1.jpg""#))
        #expect(text(f, "ppt/slides/_rels/slide1.xml.rels").contains(#"Target="../media/image2.png""#))
        #expect(text(f, "ppt/slides/_rels/slide2.xml.rels").contains(#"Id="rId5" Type="\#(PPTXFixture.imageType)" Target="../media/image1.jpg""#))
        #expect(exists(f.root.appendingPathComponent("ppt/media/image1.jpg")))
        #expect(!exists(f.root.appendingPathComponent("ppt/media/image1.png")))
        #expect(try PPTXPackage(root: f.root).mediaFiles().contains("ppt/media/image1.jpg"))
    }

    @Test func testMovieRenameUpdatesBothKindsOfReference() throws {
        let f = twoSlideDeck()
        var p = try PPTXPackage(root: f.root)
        try p.renameMedia("ppt/media/media1.avi", to: "ppt/media/media1.mp4")
        try p.save()
        let rels = text(f, "ppt/slides/_rels/slide2.xml.rels")
        #expect(rels.contains(#"Target="../media/media1.mp4""#))
        #expect(rels.contains(#"Target="/ppt/media/media1.mp4""#))
        #expect(!rels.contains(".avi"))
    }

    @Test func testRenameAddsContentTypeDefault() throws {
        let f = twoSlideDeck()
        var p = try PPTXPackage(root: f.root)
        try p.renameMedia("ppt/media/image1.png", to: "ppt/media/image1.jpg")
        try p.renameMedia("ppt/media/media1.avi", to: "ppt/media/media1.mp4")
        try p.save()
        let types = text(f, "[Content_Types].xml")
        #expect(types.contains(#"<Default Extension="jpg" ContentType="image/jpeg"/>"#))
        #expect(types.contains(#"<Default Extension="mp4" ContentType="video/mp4"/>"#))
        #expect(types.components(separatedBy: #"Extension="png""#).count == 2)
        #expect(types.hasSuffix("</Types>"))
        #expect((try? XMLDocument(contentsOf: f.root.appendingPathComponent("[Content_Types].xml"))) != nil)
    }

    @Test func testExistingContentTypeIsNotAddedTwice() throws {
        let f = PPTXFixture(extraDefaults: #"<Default Extension="JPG" ContentType="image/jpeg"/>"#)
        f.write("ppt/media/image1.png", Data([1]))
        f.addSlide(shapes: PPTXFixture.pic(cx: 1, cy: 1), images: ["rId1": "image1.png"])
        var p = try PPTXPackage(root: f.root)
        try p.renameMedia("ppt/media/image1.png", to: "ppt/media/image1.jpg")
        try p.save()
        #expect(text(f, "[Content_Types].xml").lowercased().components(separatedBy: #"extension="jpg""#).count == 2)
    }

    @Test func testRenameCollisionPicksFreeName() throws {
        let f = twoSlideDeck()
        f.write("ppt/media/image1.jpg", Data("already here".utf8))
        var p = try PPTXPackage(root: f.root)
        let final = try p.renameMedia("ppt/media/image1.png", to: "ppt/media/image1.jpg")
        try p.save()
        #expect(final != "ppt/media/image1.jpg" && final.hasSuffix(".jpg") && final.hasPrefix("ppt/media/"))
        #expect(try Data(contentsOf: f.root.appendingPathComponent("ppt/media/image1.jpg")) == Data("already here".utf8))
        #expect(try Data(contentsOf: f.root.appendingPathComponent(final)) == Data("picture".utf8))
        #expect(text(f, "ppt/slides/_rels/slide1.xml.rels").contains("../media/" + (final as NSString).lastPathComponent))
    }

    @Test func testSlideXMLBytesUntouchedAfterSave() throws {
        let f = twoSlideDeck()
        let watched = ["ppt/slides/slide1.xml", "ppt/slides/slide2.xml", "ppt/presentation.xml", "_rels/.rels"]
        let before = watched.map { try! Data(contentsOf: f.root.appendingPathComponent($0)) }
        let untouchedRels = try Data(contentsOf: f.root.appendingPathComponent("ppt/slides/_rels/slide1.xml.rels"))
        var p = try PPTXPackage(root: f.root)
        try p.renameMedia("ppt/media/media1.avi", to: "ppt/media/media1.mp4")
        try p.save()
        #expect(watched.map { try! Data(contentsOf: f.root.appendingPathComponent($0)) } == before)
        // slide1 does not use the movie, so its relationships file is not rewritten either.
        #expect(try Data(contentsOf: f.root.appendingPathComponent("ppt/slides/_rels/slide1.xml.rels")) == untouchedRels)
    }

    @Test func testSaveWithoutChangesWritesNothing() throws {
        let f = twoSlideDeck()
        let path = f.root.appendingPathComponent("[Content_Types].xml").path
        let before = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.02)
        try PPTXPackage(root: f.root).save()
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date == before)
    }

    @Test func testEscapedAndPercentEncodedTargets() throws {
        let f = PPTXFixture()
        f.write("ppt/media/my pic & co.png", Data([1]))
        f.addPart("ppt/slides/slide1.xml", shapes: PPTXFixture.pic(cx: 914_400, cy: 914_400),
                  rels: [("rId1", PPTXFixture.imageType, "../media/my%20pic%20&amp;%20co.png", false)])
        var p = try PPTXPackage(root: f.root)
        #expect(PPTXGeometry.neededPixels(package: p, ppi: 220)["ppt/media/my pic & co.png"] == CGSize(width: 220, height: 220))
        try p.renameMedia("ppt/media/my pic & co.png", to: "ppt/media/image9.jpg")
        try p.save()
        #expect(text(f, "ppt/slides/_rels/slide1.xml.rels").contains(#"Target="../media/image9.jpg""#))
    }

    @Test func testNotAPowerPointPackageThrowsDamaged() {
        let t = TempDir()
        #expect(throws: SlimError.damaged) { try PPTXPackage(root: t.url) }
        let f = PPTXFixture()
        try! FileManager.default.removeItem(at: f.root.appendingPathComponent("ppt/presentation.xml"))
        #expect(throws: SlimError.damaged) { try PPTXPackage(root: f.root) }
    }

    @Test func testRenameOfMissingFileThrows() throws {
        let f = twoSlideDeck()
        var p = try PPTXPackage(root: f.root)
        #expect(throws: SlimError.checkFailed("media file ppt/media/ghost.png is not in the package")) {
            try p.renameMedia("ppt/media/ghost.png", to: "ppt/media/ghost.jpg")
        }
    }
}
