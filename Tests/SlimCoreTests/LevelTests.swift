import Testing
@testable import SlimCore

@Suite struct LevelTests {
    @Test func testTableMatchesSpec() {
        let g = Level.gentle.settings, b = Level.balanced.settings, s = Level.strong.settings, x = Level.smallest.settings
        #expect([g.pptxPPI, b.pptxPPI, s.pptxPPI, x.pptxPPI] == [300, 220, 150, 110])
        #expect([g.keynoteLongEdge, b.keynoteLongEdge, s.keynoteLongEdge, x.keynoteLongEdge] == [3840, 2880, 1920, 1440])
        #expect([g.pdfDPIThreshold, b.pdfDPIThreshold, s.pdfDPIThreshold, x.pdfDPIThreshold] == [450, 300, 225, 165])
        #expect([g.pdfDPITarget, b.pdfDPITarget, s.pdfDPITarget, x.pdfDPITarget] == [300, 200, 150, 110])
        #expect(g.movieLongEdge == nil)
        #expect(b.movieLongEdge == 1920)
        #expect(s.movieLongEdge == 1280)
        #expect(x.movieLongEdge == 960)
        #expect([g.crfH264, b.crfH264, s.crfH264, x.crfH264] == [18, 21, 24, 27])
        #expect([g.jpegStartQuality, b.jpegStartQuality, s.jpegStartQuality, x.jpegStartQuality] == [0.90, 0.82, 0.72, 0.62])
        #expect([g.guardMeanSSIM, b.guardMeanSSIM, s.guardMeanSSIM, x.guardMeanSSIM] == [0.985, 0.975, 0.96, 0.93])
        #expect([g.guardWorstSSIM, b.guardWorstSSIM, s.guardWorstSSIM, x.guardWorstSSIM] == [0.95, 0.92, 0.88, 0.78])
        #expect([g.movieGuardMean, b.movieGuardMean, s.movieGuardMean, x.movieGuardMean] == [0.985, 0.975, 0.96, 0.94])
        #expect([g.movieGuardP5, b.movieGuardP5, s.movieGuardP5, x.movieGuardP5] == [0.975, 0.96, 0.94, 0.90])
    }

    // A PDF page is judged from the distance that fits the level: a level that gives sharpness away is not
    // judged on sharpness. The limits stay where they catch damage (docs/findings.md, "A fourth level").
    @Test func testEachLevelLooksAtPagesFromItsOwnDistance() {
        let g = Level.gentle.settings, b = Level.balanced.settings, s = Level.strong.settings, x = Level.smallest.settings
        #expect([g.pageDPI, b.pageDPI, s.pageDPI, x.pageDPI] == [150, 150, 75, 50])
        #expect([g.pageMean, b.pageMean, s.pageMean, x.pageMean] == [0.96, 0.96, 0.96, 0.96])
        #expect([g.pageWorst, b.pageWorst, s.pageWorst, x.pageWorst] == [0.80, 0.80, 0.80, 0.78])
        // Only Smallest saves a tightly packed JPEG again at its own size.
        #expect([g.sameSizeJPEGBitsPerPixel, b.sameSizeJPEGBitsPerPixel, s.sameSizeJPEGBitsPerPixel, x.sameSizeJPEGBitsPerPixel] == [2.5, 2.5, 2.5, 1.0])
    }

    @Test func testBalancedIsTheDefault() {
        #expect(ShrinkOptions().level == .balanced)
    }

    // The fourth level is one Stefan picks himself, for files that are already tightly packed. It accepts loss he can see.
    @Test func testSmallestIsAFourthLevelBeyondStrong() {
        #expect(Level.allCases == [.gentle, .balanced, .strong, .smallest])
        #expect(Level(rawValue: "smallest") == .smallest)
        #expect(Level.allCases.map(\.title) == ["Gentle", "Balanced", "Strong", "Smallest"])
    }

    @Test func testEveryStepDownTheLevelsKeepsLessAndAllowsMoreLoss() {
        let all = Level.allCases.map(\.settings)
        for (a, b) in zip(all, all.dropFirst()) {
            #expect(b.pptxPPI < a.pptxPPI && b.keynoteLongEdge < a.keynoteLongEdge)
            #expect(b.pdfDPIThreshold < a.pdfDPIThreshold && b.pdfDPITarget < a.pdfDPITarget)
            #expect((b.movieLongEdge ?? .max) < (a.movieLongEdge ?? .max) && b.crfH264 > a.crfH264)
            #expect(b.jpegStartQuality < a.jpegStartQuality && b.guardMeanSSIM < a.guardMeanSSIM && b.guardWorstSSIM < a.guardWorstSSIM)
            #expect(b.movieGuardMean < a.movieGuardMean && b.movieGuardP5 < a.movieGuardP5)
            #expect(b.pageDPI <= a.pageDPI && b.pageMean <= a.pageMean && b.pageWorst <= a.pageWorst)
            #expect(b.sameSizeJPEGBitsPerPixel <= a.sameSizeJPEGBitsPerPixel)
        }
        for s in all {
            #expect(s.pdfDPITarget < s.pdfDPIThreshold)
            // A page is never looked at more closely than its pictures are stored.
            #expect(s.pageDPI <= s.pdfDPITarget)
        }
    }

    // A PDF page that does not pass at one level gets its pictures as the next gentler level makes them.
    @Test func testGentlerWalksDownOneLevelAtATime() {
        #expect(Level.smallest.gentler == .strong)
        #expect(Level.strong.gentler == .balanced)
        #expect(Level.balanced.gentler == .gentle)
        #expect(Level.gentle.gentler == nil)
    }

    // Smallest is the one level whose loss can be seen. The app says so, in plain words, before the user picks it.
    @Test func testOnlySmallestCarriesAWarning() throws {
        let warning = try #require(Level.smallest.caution)
        #expect(warning == "Pictures get softer. Tiny text inside pictures can become unreadable.")
        #expect(!warning.contains("—") && warning.count < 80)
        for level in [Level.gentle, .balanced, .strong] { #expect(level.caution == nil) }
    }
}
