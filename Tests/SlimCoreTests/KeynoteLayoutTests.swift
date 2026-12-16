import CoreGraphics
import Foundation
import Testing
@testable import SlimCore

@Suite struct ProtoTests {
    @Test func testReadsEveryKindOfField() throws {
        let bytes = PB.v(1, 300) + PB.f(2, 1.5) + PB.d(3, -2.25) + PB.s(4, "abc") + PB.m(5, PB.v(1, 7)) + PB.v(1, 9)
        let fields = try Proto.fields(bytes)
        #expect(fields.map(\.number) == [1, 2, 3, 4, 5, 1])
        #expect(fields[0].value == .varint(300))
        #expect(fields[1].value == .fixed32(Float(1.5).bitPattern))
        #expect(fields[2].value == .fixed64(Double(-2.25).bitPattern))
        #expect(fields[3].value == .bytes(Array("abc".utf8)))
        #expect(try Proto.fields(try #require(fields[4].bytes)).first?.value == .varint(7))
        #expect(try Proto.fields([]).isEmpty)
    }

    @Test func testHelpersReadASingleFieldOfTheRightKind() throws {
        let fields = try Proto.fields(PB.v(1, 5) + PB.f(2, 3.5) + PB.d(3, 8) + PB.s(4, "x") + PB.ref(6, 42) + PB.size(7, 12, 34))
        #expect(fields.varint(1) == 5 && fields.float(2) == 3.5 && fields.double(3) == 8 && fields.text(4) == "x")
        #expect(fields.reference(6) == 42)
        #expect(fields.size(7) == CGSize(width: 12, height: 34))
        // The wrong kind, or a missing field, is "not there".
        #expect(fields.varint(2) == nil && fields.float(1) == nil && fields.double(1) == nil && fields.text(1) == nil)
        #expect(fields.reference(1) == nil && fields.size(6) == nil && fields.varint(9) == nil)
        // A field that is there twice cannot be read with certainty.
        let doubled = try Proto.fields(PB.v(1, 5) + PB.v(1, 6) + PB.ref(2, 1) + PB.ref(2, 2))
        #expect(doubled.varint(1) == nil && doubled.reference(2) == nil && doubled.all(2).count == 2)
    }

    @Test func testMalformedBytesThrow() {
        #expect(throws: SlimError.damaged) { try Proto.fields([0x08]) }                       // a number field with no number
        #expect(throws: SlimError.damaged) { try Proto.fields([0x08, 0x80]) }                 // varint cut off
        #expect(throws: SlimError.damaged) { try Proto.fields([0x12, 5, 1, 2]) }              // promises 5 bytes, gives 2
        #expect(throws: SlimError.damaged) { try Proto.fields([0x15, 1, 2]) }                 // fixed32 cut off
        #expect(throws: SlimError.damaged) { try Proto.fields([0x11, 1, 2, 3, 4]) }           // fixed64 cut off
        #expect(throws: SlimError.damaged) { try Proto.fields([0x0B, 0]) }                    // group start: not used by Keynote
        #expect(throws: SlimError.damaged) { try Proto.fields([0x00, 0]) }                    // field number 0
        #expect(throws: SlimError.damaged) { try Proto.fields([0x08] + [UInt8](repeating: 0xFF, count: 11)) }   // varint too long
    }
}

@Suite struct IWAReaderTests {
    @Test func testRecordsCarryIdTypePayloadAndMediaIds() throws {
        let a = iwaArchive(11, [TestMessage(type: 3005, payload: [1, 2, 3], dataRefs: [70, 71], objectRefs: [5])])
        let b = iwaArchive(12, [TestMessage(type: 8, payload: [])])
        let records = try IWAReader.records(Data(a + b))
        #expect(records.map(\.archive) == [11, 12])
        #expect(records.map(\.type) == [3005, 8])
        #expect(records[0].payload == [1, 2, 3] && records[1].payload.isEmpty)
        #expect(records[0].dataRefs == [70, 71] && records[1].dataRefs.isEmpty)
        #expect(records.map(\.certain) == [true, true])
        #expect(try IWAReader.records(Data()).isEmpty)
    }

    @Test func testSecondMessageMergeFlagAndPatchFieldsMakeARecordUnsure() throws {
        let two = iwaArchive(1, [TestMessage(type: 8, payload: [9, 9]), TestMessage(type: 0, payload: [7], dataRefs: [5])])
        let merged = iwaArchive(2, [TestMessage(type: 3005, payload: [4])], merge: true)
        let patchField = iwaArchive(3, [TestMessage(type: 3005, payload: [4], extraInfo: PB.v(7, 0))])
        let plain = iwaArchive(4, [TestMessage(type: 3005, payload: [4])])
        let records = try IWAReader.records(Data(two + merged + patchField + plain))
        #expect(records.map(\.archive) == [1, 1, 2, 3, 4])
        #expect(records.map(\.certain) == [false, false, false, false, true])
        #expect(records[0].payload == [9, 9] && records[1].payload == [7] && records[1].dataRefs == [5])
    }

    @Test func testCutOffOrBrokenInputThrows() {
        let whole = iwaArchive(11, [TestMessage(type: 3005, payload: [1, 2, 3, 4, 5, 6])])
        #expect(throws: SlimError.damaged) { try IWAReader.records(Data(whole.dropLast(2))) }        // payload cut off
        #expect(throws: SlimError.damaged) { try IWAReader.records(Data(whole.prefix(3))) }          // header cut off
        #expect(throws: SlimError.damaged) { try IWAReader.records(Data([4, 0xFF, 0xFF, 0xFF, 0xFF])) }
        // A header without an id, and a message without a type or a length.
        #expect(throws: SlimError.damaged) { try IWAReader.records(Data([2] + PB.m(2, []))) }
        let noLength = PB.v(1, 5) + PB.m(2, PB.v(1, 8))
        #expect(throws: SlimError.damaged) { try IWAReader.records(Data(PB.varint(UInt64(noLength.count)) + noLength)) }
    }

    @Test func testReadsAFileThroughItsSnappyChunks() throws {
        let t = TempDir("iwa")
        // More than one chunk: the first archive alone is longer than 65536 bytes.
        let raw = iwaArchive(1, [TestMessage(type: 2001, payload: [UInt8](repeating: 7, count: 70_000))]) + iwaArchive(2, [TestMessage(type: 5, payload: [1])])
        let url = t.file("a.iwa", iwaFile(raw))
        let records = try IWAReader.records(file: url)
        #expect(records.map(\.archive) == [1, 2] && records[0].payload.count == 70_000)
        #expect(throws: SlimError.damaged) { try IWAReader.records(file: t.file("junk.iwa", [9, 9, 9, 9, 9])) }
    }
}

@Suite struct KeynoteLayoutTests {
    let deck = LayoutDeck()

    private func shown(_ name: String, in layout: KeynoteLayout?) -> CGSize? {
        layout?.shownPoints(name, digest: LayoutDeck.digest(name))
    }

    @Test func testPictureOnASlideIsShownAtItsOwnSize() throws {
        deck.show()
        let slide = deck.slide()
        deck.picture(deck.data("a.jpg"), in: slide, size: (400, 300))
        let layout = try #require(try deck.layout())
        #expect(layout.slideSize == CGSize(width: 1920, height: 1080))
        #expect(shown("a.jpg", in: layout) == CGSize(width: 400, height: 300))
        #expect(shown("other.jpg", in: layout) == nil)
    }

    @Test func testGroupsDoNotChangeTheSize() throws {
        deck.show()
        let slide = deck.slide()
        let outer = deck.group(in: slide, size: (90, 90)), middle = deck.group(in: outer, size: (5000, 10)), inner = deck.group(in: middle)
        deck.picture(deck.data("deep.png"), in: inner, size: (640, 360))
        #expect(shown("deep.png", in: try deck.layout()) == CGSize(width: 640, height: 360))
    }

    @Test func testLargestUseWinsOnEachAxis() throws {
        deck.show()
        let slide = deck.slide(), other = deck.slide()
        let d = deck.data("twice.tif")
        deck.picture(d, in: slide, size: (200, 900))
        deck.picture(d, in: deck.group(in: other), size: (1000, 300))
        #expect(shown("twice.tif", in: try deck.layout()) == CGSize(width: 1000, height: 900))
    }

    @Test func testMaskedPictureCountsAsTheWholePicture() throws {
        deck.show()
        let slide = deck.slide()
        // Zoomed far in behind a small mask: the picture itself is drawn larger than the slide.
        let picture = deck.id()
        let mask = deck.mask(of: picture, size: (300, 200))
        deck.picture(deck.data("zoomed.png"), in: slide, size: (8705, 7464), mask: mask, id: picture)
        #expect(shown("zoomed.png", in: try deck.layout()) == CGSize(width: 8705, height: 7464))
    }

    @Test func testMovieAndItsPosterGetTheMovieFrame() throws {
        deck.show()
        let slide = deck.slide()
        deck.movie(deck.data("film.mp4"), poster: deck.data("poster.png"), in: slide, size: (640, 360))
        let layout = try deck.layout()
        #expect(shown("film.mp4", in: layout) == CGSize(width: 640, height: 360))
        #expect(shown("poster.png", in: layout) == CGSize(width: 640, height: 360))
    }

    @Test func testScaleActionsEnlargeAndMultiplyUpTheGroups() throws {
        deck.show()
        let slide = deck.slide()
        let group = deck.group(in: slide)
        let a = deck.picture(deck.data("a.jpg"), in: group, size: (100, 50))
        deck.picture(deck.data("b.jpg"), in: group, size: (100, 50))
        deck.picture(deck.data("c.jpg"), in: slide, size: (100, 50))
        deck.build(on: a, scale: 2)
        deck.build(on: a, scale: 1.5)
        deck.build(on: a, scale: 0.25)            // shrinking never lowers the need
        deck.build(on: group, scale: 3)
        let layout = try deck.layout()
        #expect(shown("a.jpg", in: layout) == CGSize(width: 900, height: 450))
        #expect(shown("b.jpg", in: layout) == CGSize(width: 300, height: 150))
        #expect(shown("c.jpg", in: layout) == CGSize(width: 100, height: 50))
    }

    @Test func testAnimationsThatDoNotEnlargeChangeNothing() throws {
        deck.show()
        let slide = deck.slide()
        let a = deck.picture(deck.data("a.jpg"), in: slide, size: (100, 50))
        for (kind, effect) in [("In", "apple:wipe"), ("In", "apple:zoom"), ("Out", "apple:dissolve"), ("In", "anything at all"),
                               ("Action", "apple:action-motion-path"), ("Action", "apple:action-rotation"), ("Action", "apple:action-opacity")] {
            deck.build(on: a, kind: kind, effect: effect)
        }
        // An animation on something that holds no media is none of our business, whatever it is.
        deck.build(on: deck.id(), kind: "Action", effect: "apple:action-pop")
        #expect(shown("a.jpg", in: try deck.layout()) == CGSize(width: 100, height: 50))
    }

    @Test(arguments: [0, 1, 2, 3, 4, 5, 6, 7]) func testAnAnimationSlimDoesNotUnderstandMeansCannotTell(_ variant: Int) throws {
        deck.show()
        let slide = deck.slide()
        let group = deck.group(in: slide)
        let a = deck.picture(deck.data("a.jpg"), in: group, size: (100, 50))
        deck.movie(deck.data("b.mp4"), in: slide, size: (100, 50))
        switch variant {
        case 0: deck.build(on: a, kind: "Action", effect: "apple:action-pop")
        case 1: deck.build(on: a, kind: "Emphasis", effect: "apple:wipe")
        case 2: deck.build(on: a, kind: nil, effect: "apple:wipe")
        case 3: deck.build(on: a, kind: "Action", effect: nil)
        case 4: deck.build(on: a, kind: "Action", effect: "apple:action-scale", scale: nil)         // a Scale without its factor
        case 5: deck.build(on: a, scale: .nan)
        case 6: deck.build(on: group, kind: "Action", effect: "apple:action-jiggle")              // on the group above
        default: deck.build(on: a, kind: "In", effect: "apple:wipe", patched: true)               // amended by a patch
        }
        let layout = try deck.layout()
        #expect(shown("a.jpg", in: layout) == nil)
        #expect(shown("b.mp4", in: layout) == CGSize(width: 100, height: 50), "other media are still sized")
    }

    @Test func testAnAnimationWithoutATargetMakesTheWholeDeckUnsure() throws {
        deck.show()
        deck.picture(deck.data("a.jpg"), in: deck.slide(), size: (100, 50))
        deck.build(on: nil, scale: 4)
        #expect(try deck.layout() == nil)
    }

    @Test func testAFileAlsoUsedBySomethingElseIsNotSized() throws {
        deck.show()
        let slide = deck.slide()
        let fill = deck.data("fill.jpg"), thumb = deck.data("st-1.jpg"), fine = deck.data("fine.jpg")
        deck.picture(fill, in: slide, size: (100, 50))
        deck.add(2025, PB.ref(3, fill), data: [fill])            // a style that uses it as a fill
        deck.add(4, PB.ref(2, slide) + PB.ref(16, thumb), data: [thumb])      // a slide's own thumbnail
        deck.picture(fine, in: slide, size: (100, 50))
        let layout = try deck.layout()
        #expect(shown("fill.jpg", in: layout) == nil && shown("st-1.jpg", in: layout) == nil)
        #expect(shown("fine.jpg", in: layout) == CGSize(width: 100, height: 50))
        // Listed, but used by nobody: nothing is known about it.
        _ = deck.data("unused.jpg")
        #expect(shown("unused.jpg", in: try deck.layout()) == nil)
    }

    @Test func testBrokenParentChainsAreNotSized() throws {
        deck.show()
        let slide = deck.slide()
        deck.picture(deck.data("orphan.jpg"), in: nil, size: (100, 50))
        deck.picture(deck.data("lost.jpg"), in: 555_555, size: (100, 50))                         // parent does not exist
        let textBox = deck.add(2011, PB.m(1, PB.m(1, LayoutDeck.drawable(parent: slide, size: (300, 300)))))
        deck.picture(deck.data("inline.jpg"), in: textBox, size: (100, 50))                       // inside something that is not a group
        let g1 = deck.id(), g2 = deck.id()
        _ = deck.group(in: g2, id: g1); _ = deck.group(in: g1, id: g2)
        deck.picture(deck.data("loop.jpg"), in: g1, size: (100, 50))
        let template = deck.add(6, PB.s(1, "another kind of slide"))
        deck.picture(deck.data("six.jpg"), in: template, size: (100, 50))                         // only type 5 was ever seen as a slide
        let badGroup = deck.add(3008, PB.s(2, "no drawable inside"))
        deck.picture(deck.data("badgroup.jpg"), in: badGroup, size: (100, 50))
        deck.picture(deck.data("fine.jpg"), in: deck.group(in: slide), size: (100, 50))
        let layout = try deck.layout()
        for name in ["orphan.jpg", "lost.jpg", "inline.jpg", "loop.jpg", "six.jpg", "badgroup.jpg"] { #expect(shown(name, in: layout) == nil, "\(name)") }
        #expect(shown("fine.jpg", in: layout) == CGSize(width: 100, height: 50))
    }

    @Test func testAnUnreadableSizeIsNotSized() throws {
        deck.show()
        let slide = deck.slide()
        deck.picture(deck.data("none.jpg"), in: slide, size: nil)
        deck.picture(deck.data("zero.jpg"), in: slide, size: (0, 50))
        deck.picture(deck.data("negative.jpg"), in: slide, size: (100, -50))
        deck.picture(deck.data("nan.jpg"), in: slide, size: (.nan, 50))
        deck.picture(deck.data("endless.jpg"), in: slide, size: (.infinity, 50))
        // One good use does not rescue a file that also has a use Slim cannot read.
        let mixed = deck.data("mixed.jpg")
        deck.picture(mixed, in: slide, size: (100, 50)); deck.picture(mixed, in: slide, size: nil)
        let layout = try deck.layout()
        for name in ["none.jpg", "zero.jpg", "negative.jpg", "nan.jpg", "endless.jpg", "mixed.jpg"] { #expect(shown(name, in: layout) == nil, "\(name)") }
    }

    @Test func testAPatchedPictureOrGroupIsNotSized() throws {
        deck.show()
        let slide = deck.slide()
        let a = deck.data("patched.jpg"), b = deck.data("in-patched-group.jpg"), c = deck.data("fine.jpg")
        // The same records Keynote writes, each with a second message that amends it.
        let patch = TestMessage(type: 0, payload: PB.v(7, 1), extraInfo: PB.v(7, 0))
        func twoMessages(_ type: Int, _ payload: [UInt8], data: [UInt64]) -> UInt64 {
            let id = deck.id()
            deck.addRaw(iwaArchive(id, [TestMessage(type: type, payload: payload, dataRefs: data), patch], merge: true))
            return id
        }
        _ = twoMessages(3005, PB.m(1, LayoutDeck.drawable(parent: slide, size: (100, 50))) + PB.ref(11, a), data: [a])
        let group = twoMessages(3008, PB.m(1, LayoutDeck.drawable(parent: slide, size: (100, 50))), data: [])
        deck.picture(b, in: group, size: (100, 50))
        deck.picture(c, in: slide, size: (100, 50))
        let layout = try deck.layout()
        #expect(shown("patched.jpg", in: layout) == nil && shown("in-patched-group.jpg", in: layout) == nil)
        #expect(shown("fine.jpg", in: layout) == CGSize(width: 100, height: 50))
    }

    @Test(arguments: [0, 1, 2, 3, 4, 5, 6]) func testNoLayoutUnlessTheDeckIsReadWithCertainty(_ variant: Int) throws {
        let slide = deck.slide()
        deck.picture(deck.data("a.jpg"), in: slide, size: (100, 50))
        var records: [IWARecord]
        switch variant {
        case 0: records = try deck.records()                                                    // no show record
        case 1: deck.show(); deck.show(); records = try deck.records()                         // two of them
        case 2: deck.add(2, PB.ref(2, 1)); records = try deck.records()                        // a show without a slide size
        case 3: deck.show(0, 1080); records = try deck.records()                               // a slide of no width
        case 4: deck.show(); records = try IWAReader.records(Data(deck.archives.flatMap { $0 }))      // no media list
        case 5: deck.show(); records = try deck.records() + IWAReader.records(Data(deck.metadataArchive))   // two media lists
        default:                                                                                // the show record carries a patch
            deck.addRaw(iwaArchive(deck.id(), [TestMessage(type: 2, payload: PB.size(4, 1920, 1080))], merge: true))
            records = try deck.records()
        }
        #expect(KeynoteLayout(records: records) == nil)
    }

    @Test func testAnIdUsedByTwoRecordsMakesTheDeckUnsure() throws {
        deck.show()
        let slide = deck.slide()
        deck.picture(deck.data("a.jpg"), in: slide, size: (100, 50), id: 4242)
        #expect(try deck.layout() != nil)
        deck.picture(deck.data("b.jpg"), in: slide, size: (900, 900), id: 4242)
        #expect(try deck.layout() == nil)
    }

    @Test func testFilesAreMatchedByNameAndChecksum() throws {
        deck.show()
        let slide = deck.slide()
        deck.picture(deck.data("named.jpg"), in: slide, size: (100, 50))
        deck.picture(deck.data("only-preferred.jpg", preferredOnly: true), in: slide, size: (100, 50))
        deck.picture(deck.data("Übergröße.png"), in: slide, size: (100, 50))
        // Two entries that claim the same file name: neither can be trusted.
        deck.picture(deck.data("double.jpg"), in: slide, size: (100, 50))
        deck.picture(deck.data("double.jpg"), in: slide, size: (300, 300))
        let layout = try #require(try deck.layout())
        #expect(shown("named.jpg", in: layout) == CGSize(width: 100, height: 50))
        #expect(shown("preferred-named.jpg", in: layout) == nil, "the stored file name counts, not the preferred one")
        #expect(shown("only-preferred.jpg", in: layout) == CGSize(width: 100, height: 50))
        #expect(layout.shownPoints("named.jpg", digest: sha1(Data("different bytes".utf8))) == nil, "a file with another checksum is another file")
        #expect(shown("double.jpg", in: layout) == nil)
        // The same name, spelled with the letter and its dots apart, as some disks store it.
        let apart = "Übergröße.png".decomposedStringWithCanonicalMapping
        #expect(apart.unicodeScalars.count != "Übergröße.png".precomposedStringWithCanonicalMapping.unicodeScalars.count)
        #expect(layout.shownPoints(apart, digest: LayoutDeck.digest("Übergröße.png")) == CGSize(width: 100, height: 50))
    }

    @Test func testNeededPixelsFollowTheLevelAndTheSlideSize() throws {
        deck.show(1920, 1080)
        let slide = deck.slide()
        deck.picture(deck.data("a.jpg"), in: slide, size: (400, 300))
        deck.picture(deck.data("full.jpg"), in: slide, size: (1920, 1080))
        deck.picture(deck.data("odd.jpg"), in: slide, size: (100.3, 33.4))
        let layout = try #require(try deck.layout())
        func need(_ name: String, _ level: Level) -> CGSize? { layout.neededPixels(name, digest: LayoutDeck.digest(name), longEdge: level.settings.keynoteLongEdge) }
        // A picture that fills the slide gets what the long-side cap gave it.
        #expect(need("full.jpg", .gentle) == CGSize(width: 3840, height: 2160))
        #expect(need("full.jpg", .balanced) == CGSize(width: 2880, height: 1620))
        #expect(need("full.jpg", .strong) == CGSize(width: 1920, height: 1080))
        #expect(need("full.jpg", .smallest) == CGSize(width: 1440, height: 810))
        #expect(need("a.jpg", .balanced) == CGSize(width: 600, height: 450))
        #expect(need("odd.jpg", .balanced) == CGSize(width: 151, height: 51), "rounded up, never down")
        #expect(need("missing.jpg", .balanced) == nil)

        // An old 4:3 deck, and an upright one: the slide's long side maps to the level's number.
        let old = LayoutDeck(); old.show(1024, 768)
        old.picture(old.data("a.jpg"), in: old.slide(), size: (512, 100))
        #expect(try #require(try old.layout()).neededPixels("a.jpg", digest: LayoutDeck.digest("a.jpg"), longEdge: 2880) == CGSize(width: 1440, height: 282))
        let upright = LayoutDeck(); upright.show(1080, 1920)
        upright.picture(upright.data("a.jpg"), in: upright.slide(), size: (1080, 960))
        #expect(try #require(try upright.layout()).neededPixels("a.jpg", digest: LayoutDeck.digest("a.jpg"), longEdge: 2880) == CGSize(width: 1620, height: 1440))
    }

    @Test func testReadsEveryIndexFileOfAnUnpackedDeck() throws {
        let t = TempDir("layout")
        deck.show()
        let slide = deck.slide()
        deck.picture(deck.data("a.jpg"), in: slide, size: (400, 300))
        deck.write(to: t.url)
        // A second picture in its own file, one folder deeper, as Keynote does for slides and tables.
        let extra = LayoutDeck.drawable(parent: slide, size: (800, 100))
        let id: UInt64 = 77_777
        _ = t.file("Index/Tables/More.iwa", iwaFile(iwaArchive(id, [TestMessage(type: 3005, payload: PB.m(1, extra) + PB.ref(11, 11), dataRefs: [11])])))
        _ = t.file("Index/readme.txt", Array("not an index file".utf8))
        let layout = try #require(KeynoteLayout.read(indexRoot: t.url))
        #expect(layout.shownPoints("a.jpg", digest: LayoutDeck.digest("a.jpg")) == CGSize(width: 800, height: 300))
        #expect(layout.sizedFiles == 1)

        // One index file that cannot be read: some use might hide in it, so nothing is certain.
        _ = t.file("Index/Slide-9.iwa", [0, 3, 0, 0, 50, 5 << 2, 1])
        #expect(KeynoteLayout.read(indexRoot: t.url) == nil)
        #expect(KeynoteLayout.read(indexRoot: t.sub("empty")) == nil)
    }
}

/// The handler with a readable slide layout: media are sized by how large they are shown.
@Suite struct KeynoteLayoutHandlerTests {
    static let both = [ShrunkLayoutKeynote.single, ShrunkLayoutKeynote.folder]

    @Test(arguments: both) func testPictureIsSizedToItsPlaceOnTheSlide(_ k: ShrunkLayoutKeynote) {
        // 400 x 300 points at 1.5 pixels per point. The long-side cap alone would have kept 2880 pixels.
        #expect(k.pixels("Data/big-1.jpg") == [600, 450])
        #expect(k.data("Data/big-1.jpg").count < k.original("Data/big-1.jpg").count / 10)
    }

    @Test(arguments: both) func testPictureUsedTwiceIsSizedForItsLargestUse(_ k: ShrunkLayoutKeynote) {
        #expect(k.pixels("Data/twice-2.jpg") == [1500, 1000])
    }

    @Test(arguments: both) func testScaleActionKeepsThePixelsItNeeds(_ k: ShrunkLayoutKeynote) {
        // 240 x 180 points, enlarged two times by a Scale action: 480 x 360 points, 720 x 540 pixels.
        #expect(k.pixels("Data/grow-3.jpg") == [720, 540])
    }

    @Test(arguments: both) func testPictureWithAUseSlimCannotReadKeepsTheCap(_ k: ShrunkLayoutKeynote) {
        #expect(k.pixels("Data/fill-4.jpg") == [2880, 2160])
    }

    @Test(arguments: both) func testTIFFIsSizedAndStaysTIFF(_ k: ShrunkLayoutKeynote) {
        #expect(MediaSniffer.type(ofHeader: [UInt8](k.data("Data/scan-5.tif").prefix(32))) == .tiff)
        #expect(k.pixels("Data/scan-5.tif") == [1200, 960])
    }

    @Test(arguments: both) func testMovieIsSizedToItsFrameButNotBelowTheFloor(_ k: ShrunkLayoutKeynote) throws {
        // Shown at 300 x 169 pixels; a movie never goes below 640 on its long side.
        let p = try MovieShrinker.probe(k.unpacked.appendingPathComponent("Data/film-6.mov"), tools: Movies.tools)
        #expect(p.codec == "h264" && p.width == 640 && p.height == 360)
        #expect(String(decoding: k.data("Data/film-6.mov").prefix(12).suffix(4), as: UTF8.self) == "qt  ")
    }

    @Test(arguments: both) func testPosterIsSizedLikeItsMovieAndStaysPNG(_ k: ShrunkLayoutKeynote) {
        #expect(MediaSniffer.type(ofHeader: [UInt8](k.data("Data/poster-7.png").prefix(32))) == .png)
        let px = k.pixels("Data/poster-7.png")
        #expect(px.count == 2 && (300...302).contains(px[0]) && (169...170).contains(px[1]))
    }

    @Test(arguments: both) func testThumbnailAndLeanPictureAreUntouched(_ k: ShrunkLayoutKeynote) {
        #expect(k.data("Data/big-small-8.jpg") == k.original("Data/big-small-8.jpg"))
        #expect(k.data("Data/lean-9.jpg") == k.original("Data/lean-9.jpg"))
        #expect(k.report.items.first { $0.name == "lean-9.jpg" }?.action == .kept(reason: "no safe gain"))
    }

    @Test(arguments: both) func testIndexIsOnlyTouchedInTheChecksumList(_ k: ShrunkLayoutKeynote) throws {
        for name in ["Index/Document.iwa", "Index/Slide-77.iwa", "Metadata/x.plist", "preview.jpg"] { #expect(k.data(name) == k.original(name), "\(name)") }
        let list = try IWAPatcher(k.data("Index/Metadata.iwa"))
        for name in ["Data/big-1.jpg", "Data/twice-2.jpg", "Data/grow-3.jpg", "Data/fill-4.jpg", "Data/scan-5.tif", "Data/film-6.mov", "Data/poster-7.png"] {
            #expect(list.count(of: sha1(k.data(name))) == 1, "new checksum of \(name)")
            #expect(list.count(of: try #require(k.fixture.digests[name])) == 0, "old checksum of \(name)")
        }
        #expect(list.raw.count == (try IWAPatcher(k.original("Index/Metadata.iwa"))).raw.count)
    }

    @Test(arguments: both) func testTheCopyStillCarriesAReadableLayout(_ k: ShrunkLayoutKeynote) throws {
        // The copy's index must read like the original's, now with the new checksums.
        let layout = try #require(KeynoteLayout.read(indexRoot: k.unpacked))
        #expect(layout.shownPoints("big-1.jpg", digest: sha1(k.data("Data/big-1.jpg"))) == CGSize(width: 400, height: 300))
        #expect(layout.shownPoints("big-1.jpg", digest: try #require(k.fixture.digests["Data/big-1.jpg"])) == nil)
        #expect(layout.shownPoints("film-6.mov", digest: sha1(k.data("Data/film-6.mov"))) == CGSize(width: 200, height: 112.5))
    }

    @Test(arguments: both) func testNamesAndOriginalAreUnchanged(_ k: ShrunkLayoutKeynote) throws {
        #expect(ShrunkKeynote.snapshot(k.fixture.input) == k.inputBefore)
        if k.fixture.form == .singleFile {
            #expect(try ZipArchive.list(k.output).map(\.name) == k.fixture.names)
        } else {
            #expect(Set(ShrunkKeynote.snapshot(k.output).keys) == Set(k.inputBefore.keys))
        }
    }

    @Test(arguments: both) func testShrinkingTheCopyAgainChangesNothing(_ k: ShrunkLayoutKeynote) throws {
        let second = try #require(k.second)
        #expect(second.items.count == k.report.items.count)
        for item in second.items { #expect(item.action != .shrunk, "\(item.name) was shrunk a second time") }
    }

    @Test func testAnUnreadableIndexFileMeansCapsOnlyAsBefore() throws {
        let k = ShrunkLayoutKeynote.brokenIndex
        #expect(k.pixels("Data/big-1.jpg") == [2880, 2160])
        #expect(k.pixels("Data/twice-2.jpg") == [3000, 2000], "a cut under 10 percent is skipped")
        #expect(k.pixels("Data/fill-4.jpg") == [2880, 2160])
        #expect(k.pixels("Data/scan-5.tif") == [2000, 1600])
        let p = try MovieShrinker.probe(k.unpacked.appendingPathComponent("Data/film-6.mov"), tools: Movies.tools)
        #expect(p.width == 1280 && p.height == 720)
        #expect(k.data("Index/Slide-77.iwa") == k.original("Index/Slide-77.iwa"))
    }
}
