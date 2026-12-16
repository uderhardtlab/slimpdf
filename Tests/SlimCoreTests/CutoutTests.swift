import CoreGraphics
import Foundation
import Testing
@testable import SlimCore

@Suite struct CutoutTests {
    private func mask(_ w: Int, _ h: Int, _ f: (Int, Int) -> UInt8) -> CGImage { Pictures.plane(w, h, f) }

    // The left half shows and is pale yellow. The right half is hidden and stored black, as PDF writers store it.
    private let colour = Pictures.make(400, 200) { x, _ in x < 200 ? (250, 240, 170, 255) : (0, 0, 0, 255) }

    @Test func testHiddenColourDoesNotLeakIntoWhatShowsWhenResized() throws {
        let cut = try #require(Cutout.remake(colour: colour, mask: mask(400, 200) { x, _ in x < 200 ? 255 : 0 }, size: CGSize(width: 100, height: 50)))
        #expect(cut.colour.width == 100 && cut.colour.height == 50 && cut.mask.width == 100 && cut.mask.height == 50)
        let px = Pictures.bytes(of: cut.colour)
        // Every pixel is the pale yellow: the ones that show, and the hidden ones, which took their colour from them.
        // A plain resize mixes black into the edge.
        var off: [String] = []
        for y in 0..<50 { for x in 0..<100 {
            let i = (y * 100 + x) * 4
            if abs(Int(px[i]) - 250) > 2 || abs(Int(px[i + 1]) - 240) > 2 || abs(Int(px[i + 2]) - 170) > 2 { off.append("\(x),\(y): \(px[i]),\(px[i + 1]),\(px[i + 2])") }
        } }
        #expect(off.isEmpty, "\(off.count) pixels are off, first \(off.prefix(3))")
        let plain = Pictures.bytes(of: try #require(ImageShrinker.render(colour, size: CGSize(width: 100, height: 50), keepAlpha: false)))
        #expect(Int(plain[(25 * 100 + 49) * 4]) < 240 || Int(plain[(25 * 100 + 50) * 4]) > 10)      // the leak this guards against
        // The mask came along: showing on the left, hidden on the right.
        let m = Pictures.bytes(of: cut.mask)
        #expect(m[(25 * 100 + 10) * 4] > 250 && m[(25 * 100 + 90) * 4] < 5)
    }

    @Test func testAtItsOwnSizeWhatShowsKeepsItsExactColoursAndWhatIsHiddenTakesTheColourAround() throws {
        // A photo with every seventh diagonal hidden. As in a PDF, the hidden pixels are stored black.
        let before = Pictures.bytes(of: Pictures.image(.photo, 120, 90))
        func hidden(_ x: Int, _ y: Int) -> Bool { (x + y) % 7 == 0 }
        let stored = Pictures.make(120, 90) { x, y in
            let i = (y * 120 + x) * 4
            return hidden(x, y) ? (0, 0, 0, 255) : (before[i], before[i + 1], before[i + 2], 255)
        }
        let cut = try #require(Cutout.remake(colour: stored, mask: mask(120, 90) { x, y in hidden(x, y) ? 0 : 255 }, size: CGSize(width: 120, height: 90)))
        let after = Pictures.bytes(of: cut.colour), m = Pictures.bytes(of: cut.mask)
        var changed = 0, filled = 0, lines = 0
        for y in 0..<90 { for x in 0..<120 {
            let i = (y * 120 + x) * 4
            if m[i] != (hidden(x, y) ? 0 : 255) { changed += 1 }
            if hidden(x, y) {
                lines += 1
                // Close to what the photo had there before it was blacked out.
                if abs(Int(after[i]) - Int(before[i])) <= 16 && abs(Int(after[i + 1]) - Int(before[i + 1])) <= 16 { filled += 1 }
            } else if after[i] != before[i] || after[i + 1] != before[i + 1] || after[i + 2] != before[i + 2] { changed += 1 }
        } }
        #expect(changed == 0)
        #expect(filled > lines * 9 / 10, "\(filled) of \(lines) hidden pixels took the colour around them")
    }

    /// The numbers a result holds, as they are: 4 per pixel for colour (the fourth unused), 1 per pixel for grey and masks.
    private func numbers(_ image: CGImage) throws -> [UInt8] {
        let data = try #require(image.dataProvider?.data as Data?)
        #expect(image.bytesPerRow == image.width * image.bitsPerPixel / 8)
        return [UInt8](data)
    }

    /// Discs with a hard edge that falls between the pixels of the smaller picture. Hidden pixels are black.
    private func inDisc(_ x: Int, _ y: Int) -> Bool { let dx = Double(x % 150) - 75, dy = Double(y % 150) - 75; return dx * dx + dy * dy < 55 * 55 }
    private func discs(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> (colour: CGImage, mask: CGImage) {
        (Pictures.make(900, 675) { x, y in inDisc(x, y) ? (r, g, b, 255) : (0, 0, 0, 255) }, mask(900, 675) { x, y in inDisc(x, y) ? 255 : 0 })
    }

    // The resize overshoots a little next to a hard edge. The sums need room for that, or the colour comes back too bright.
    @Test func testAHardEdgeBetweenPixelsKeepsItsColour() throws {
        let art = discs(250, 240, 170)
        let cut = try #require(Cutout.remake(colour: art.colour, mask: art.mask, size: CGSize(width: 300, height: 225)))
        let px = try numbers(cut.colour)
        var off: [String] = []
        for i in 0..<(300 * 225) where abs(Int(px[i * 4]) - 250) > 2 || abs(Int(px[i * 4 + 1]) - 240) > 2 || abs(Int(px[i * 4 + 2]) - 170) > 2 {
            off.append("\(i % 300),\(i / 300): \(px[i * 4]),\(px[i * 4 + 1]),\(px[i * 4 + 2])")
        }
        #expect(off.isEmpty, "\(off.count) pixels are off, first \(off.prefix(3))")
        // Well inside a disc the mask is fully showing, well outside fully hidden.
        let m = try numbers(cut.mask)
        #expect(m[25 * 300 + 25] == 255 && m[0] == 0)
    }

    @Test func testGreyPictureStaysGreyAndKeepsItsValues() throws {
        let grey = Pictures.plane(900, 675) { x, y in inDisc(x, y) ? 128 : 0 }
        let cut = try #require(Cutout.remake(colour: grey, mask: mask(900, 675) { x, y in inDisc(x, y) ? 255 : 0 }, size: CGSize(width: 300, height: 225)))
        #expect(cut.colour.colorSpace?.model == .monochrome && cut.colour.bitsPerPixel == 8 && cut.colour.width == 300)
        let v = try numbers(cut.colour)
        #expect(v.count == 300 * 225)
        let off = v.filter { abs(Int($0) - 128) > 2 }
        #expect(off.isEmpty, "\(off.count) grey values are off, such as \(off.prefix(3))")
    }

    // The numbers go back under the PDF's own colour space, so they must not pass through another one on the way.
    @Test func testNumbersStayInThePicturesOwnColourSpace() throws {
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        func picture(_ w: Int, _ h: Int, _ f: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
            var raw = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h { for x in 0..<w { let c = f(x, y), i = (y * w + x) * 4; raw[i] = c.0; raw[i + 1] = c.1; raw[i + 2] = c.2 } }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: p3,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(raw) as CFData)!,
                           decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        // A colour that sRGB cannot hold: a trip through sRGB would change these numbers.
        let vivid = picture(200, 100) { x, y in x < 150 ? (10, UInt8(200 + y % 40), 90) : (0, 0, 0) }
        let shows = mask(200, 100) { x, _ in x < 150 ? 255 : 0 }
        let same = try #require(Cutout.remake(colour: vivid, mask: shows, size: CGSize(width: 200, height: 100)))
        #expect(same.colour.colorSpace?.name == CGColorSpace.displayP3)
        let a = try numbers(same.colour)
        var changed = 0
        for y in 0..<100 { for x in 0..<150 { let i = (y * 200 + x) * 4; if a[i] != 10 || a[i + 1] != UInt8(200 + y % 40) || a[i + 2] != 90 { changed += 1 } } }
        #expect(changed == 0)
        let flat = picture(200, 100) { x, _ in x < 150 ? (10, 220, 90) : (0, 0, 0) }
        let small = try #require(Cutout.remake(colour: flat, mask: shows, size: CGSize(width: 100, height: 50)))
        #expect(small.colour.colorSpace?.name == CGColorSpace.displayP3)
        let b = try numbers(small.colour)
        let off = (0..<(100 * 50)).filter { abs(Int(b[$0 * 4]) - 10) > 1 || abs(Int(b[$0 * 4 + 1]) - 220) > 1 || abs(Int(b[$0 * 4 + 2]) - 90) > 1 }
        #expect(off.isEmpty, "\(off.count) pixels changed their numbers")
    }

    @Test func testAHalfShowingPictureStaysHalfShowingWhenResized() throws {
        let flat = Pictures.make(400, 200) { _, _ in (200, 100, 50, 255) }
        let cut = try #require(Cutout.remake(colour: flat, mask: mask(400, 200) { _, _ in 128 }, size: CGSize(width: 100, height: 50)))
        let m = try numbers(cut.mask), px = try numbers(cut.colour)
        #expect(m.allSatisfy { abs(Int($0) - 128) <= 1 })
        #expect((0..<(100 * 50)).allSatisfy { abs(Int(px[$0 * 4]) - 200) <= 1 && abs(Int(px[$0 * 4 + 1]) - 100) <= 1 && abs(Int(px[$0 * 4 + 2]) - 50) <= 1 })
    }

    // A pixel that barely shows often carries a colour that is off: after a resize, and in files whose writer worked
    // with weighted colours. It keeps its colour, since it does show, but the hidden pixels behind it take theirs from
    // pixels that show well.
    @Test func testAPixelThatBarelyShowsKeepsItsColourButDoesNotPassItOn() throws {
        let stored = Pictures.make(60, 20) { x, _ in x < 20 ? (200, 60, 60, 255) : x == 20 ? (0, 0, 255, 255) : (0, 0, 0, 255) }
        func at(_ px: [UInt8], _ x: Int) -> [Int] { let i = (10 * 60 + x) * 4; return [Int(px[i]), Int(px[i + 1]), Int(px[i + 2])] }
        func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 2 } }
        let cut = try #require(Cutout.remake(colour: stored, mask: mask(60, 20) { x, _ in x < 20 ? 255 : x == 20 ? 4 : 0 }, size: CGSize(width: 60, height: 20)))
        let px = Pictures.bytes(of: cut.colour)
        #expect(at(px, 20) == [0, 0, 255])                                   // shows 1.6 percent: still keeps its blue
        #expect(near(at(px, 40), [200, 60, 60]), "\(at(px, 40))")           // hidden: red from the pixels that show well, not blue
        // A picture with nothing but faint pixels still fills what is hidden from them.
        let ghost = try #require(Cutout.remake(colour: stored, mask: mask(60, 20) { x, _ in x <= 20 ? 16 : 0 }, size: CGSize(width: 60, height: 20)))
        #expect(near(at(Pictures.bytes(of: ghost.colour), 40), [0, 0, 255]))
    }

    @Test func testWhatShowsOnAPlainGroundIsTheColourMixedWithTheGroundByTheMask() throws {
        let flat = Pictures.make(30, 10) { _, _ in (200, 100, 50, 255) }
        let thirds = mask(30, 10) { x, _ in x < 10 ? 255 : x < 20 ? 128 : 0 }
        func at(_ image: CGImage, _ x: Int) -> [Int] { let px = Pictures.bytes(of: image), i = (5 * 30 + x) * 4; return [Int(px[i]), Int(px[i + 1]), Int(px[i + 2])] }
        func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= 1 } }
        let onWhite = try #require(Cutout.shown(flat, through: thirds, on: 255)), onBlack = try #require(Cutout.shown(flat, through: thirds, on: 0))
        #expect(onWhite.width == 30 && onWhite.height == 10)
        #expect(at(onWhite, 5) == [200, 100, 50] && near(at(onWhite, 15), [227, 177, 152]) && at(onWhite, 25) == [255, 255, 255], "\(at(onWhite, 15))")
        #expect(at(onBlack, 5) == [200, 100, 50] && near(at(onBlack, 15), [100, 50, 25]) && at(onBlack, 25) == [0, 0, 0], "\(at(onBlack, 15))")
        // A grey picture stays grey.
        let grey = try #require(Cutout.shown(Pictures.plane(30, 10) { _, _ in 100 }, through: thirds, on: 255))
        #expect(grey.colorSpace?.model == .monochrome && near(at(grey, 15), [178, 178, 178]), "\(at(grey, 15))")
    }

    // A JPEG of a see-through picture is judged by what shows of it. What the mask hides cannot be seen, however
    // different it is, and must neither spoil the verdict nor sweeten it.
    @Test func testLikenessOfSeeThroughPicturesLooksOnlyAtWhatShows() throws {
        let photo = Pictures.image(.photo, 200, 200), own = Pictures.bytes(of: photo)
        // The same photo, wrecked from the middle to the right.
        let wrecked = Pictures.make(200, 200) { x, y in
            let i = (y * 200 + x) * 4
            return x < 100 ? (own[i], own[i + 1], own[i + 2], 255) : (UInt8((x * 37 + y * 91) % 256), 0, 255, 255)
        }
        let left = mask(200, 200) { x, _ in x < 100 ? 255 : 0 }, right = mask(200, 200) { x, _ in x < 100 ? 0 : 255 }
        let hiddenDamage = Cutout.likeness(photo, wrecked, through: left)
        #expect(hiddenDamage.mean > 0.999 && hiddenDamage.worst > 0.999, "\(hiddenDamage)")
        let shownDamage = Cutout.likeness(photo, wrecked, through: right)
        #expect(shownDamage.worst < 0.5 && shownDamage.mean < 0.9, "\(shownDamage)")
        // Ordinary comparison is fooled both ways: it sees the hidden damage, and lets the undamaged half lift the average.
        let plain = QualityGuard.compare(photo, wrecked)
        #expect(plain.worst < 0.5 && plain.mean > shownDamage.mean)
        // Damage that half shows still counts.
        let halfShown = Cutout.likeness(photo, wrecked, through: mask(200, 200) { x, _ in x < 100 ? 0 : 128 })
        #expect(halfShown.worst < 0.8, "\(halfShown)")
        // Pictures that cannot be laid over each other are not alike.
        #expect(Cutout.likeness(photo, Pictures.image(.photo, 100, 100), through: left).mean == 0)
    }

    @Test func testAMaskOfAnotherSizeIsFittedToThePicture() throws {
        let cut = try #require(Cutout.remake(colour: colour, mask: mask(40, 20) { x, _ in x < 20 ? 255 : 0 }, size: CGSize(width: 400, height: 200)))
        #expect(cut.mask.width == 400 && cut.mask.height == 200)
        let m = Pictures.bytes(of: cut.mask), px = Pictures.bytes(of: cut.colour)
        #expect(m[(100 * 400 + 100) * 4] > 250 && m[(100 * 400 + 300) * 4] < 5)
        // What shows keeps its colour.
        #expect(px[(100 * 400 + 100) * 4] == 250 && px[(100 * 400 + 100) * 4 + 1] == 240 && px[(100 * 400 + 100) * 4 + 2] == 170)
    }

    @Test func testNothingShowingAndEverythingShowingBothComeThrough() throws {
        let none = try #require(Cutout.remake(colour: colour, mask: mask(400, 200) { _, _ in 0 }, size: CGSize(width: 100, height: 50)))
        #expect(Pictures.bytes(of: none.mask).enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
        let all = try #require(Cutout.remake(colour: colour, mask: mask(400, 200) { _, _ in 255 }, size: CGSize(width: 400, height: 200)))
        #expect(Pictures.bytes(of: all.colour) == Pictures.bytes(of: colour))
    }
}
