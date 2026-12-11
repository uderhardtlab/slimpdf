import Testing
@testable import SlimCore

@Suite struct LevelTests {
    @Test func testTableMatchesSpec() {
        let g = Level.gentle.settings, b = Level.balanced.settings, s = Level.strong.settings
        #expect([g.pptxPPI, b.pptxPPI, s.pptxPPI] == [300, 220, 150])
        #expect([g.keynoteLongEdge, b.keynoteLongEdge, s.keynoteLongEdge] == [3840, 2880, 1920])
        #expect([g.pdfDPIThreshold, b.pdfDPIThreshold, s.pdfDPIThreshold] == [450, 300, 225])
        #expect([g.pdfDPITarget, b.pdfDPITarget, s.pdfDPITarget] == [300, 200, 150])
        #expect(g.movieLongEdge == nil)
        #expect(b.movieLongEdge == 1920)
        #expect(s.movieLongEdge == 1280)
        #expect([g.crfH264, b.crfH264, s.crfH264] == [18, 21, 24])
        #expect([g.jpegStartQuality, b.jpegStartQuality, s.jpegStartQuality] == [0.90, 0.82, 0.72])
        #expect([g.guardMeanSSIM, b.guardMeanSSIM, s.guardMeanSSIM] == [0.985, 0.975, 0.96])
        #expect([g.guardWorstSSIM, b.guardWorstSSIM, s.guardWorstSSIM] == [0.95, 0.92, 0.88])
        #expect([g.movieGuardMean, b.movieGuardMean, s.movieGuardMean] == [0.985, 0.975, 0.96])
        #expect([g.movieGuardP5, b.movieGuardP5, s.movieGuardP5] == [0.975, 0.96, 0.94])
    }

    @Test func testBalancedIsTheDefaultAndGentlerWalksDown() {
        #expect(ShrinkOptions().level == .balanced)
        #expect(Level.strong.gentler == .balanced)
        #expect(Level.balanced.gentler == .gentle)
        #expect(Level.gentle.gentler == nil)
    }
}
