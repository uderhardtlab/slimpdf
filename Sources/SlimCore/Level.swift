import Foundation

/// How strongly Slim shrinks. Values come from the design (section 9) as amended by docs/findings.md.
public enum Level: String, CaseIterable, Sendable {
    case gentle, balanced, strong

    public var settings: LevelSettings {
        switch self {
        case .gentle:
            return LevelSettings(pptxPPI: 300, keynoteLongEdge: 3840, pdfDPIThreshold: 450, pdfDPITarget: 300,
                                 movieLongEdge: nil, crfH264: 18, jpegStartQuality: 0.90,
                                 guardMeanSSIM: 0.985, guardWorstSSIM: 0.95, movieGuardMean: 0.985, movieGuardP5: 0.975)
        case .balanced:
            return LevelSettings(pptxPPI: 220, keynoteLongEdge: 2880, pdfDPIThreshold: 300, pdfDPITarget: 200,
                                 movieLongEdge: 1920, crfH264: 21, jpegStartQuality: 0.82,
                                 guardMeanSSIM: 0.975, guardWorstSSIM: 0.92, movieGuardMean: 0.975, movieGuardP5: 0.96)
        case .strong:
            return LevelSettings(pptxPPI: 150, keynoteLongEdge: 1920, pdfDPIThreshold: 225, pdfDPITarget: 150,
                                 movieLongEdge: 1280, crfH264: 24, jpegStartQuality: 0.72,
                                 guardMeanSSIM: 0.96, guardWorstSSIM: 0.88, movieGuardMean: 0.96, movieGuardP5: 0.94)
        }
    }

    /// The next gentler level, or nil for the gentlest.
    public var gentler: Level? {
        switch self {
        case .strong: return .balanced
        case .balanced: return .gentle
        case .gentle: return nil
        }
    }
}

public struct LevelSettings: Sendable, Equatable {
    /// PowerPoint pictures: pixels kept per inch as shown on the slide.
    public let pptxPPI: Double
    /// Keynote pictures: cap on the longest side, in pixels.
    public let keynoteLongEdge: Int
    /// PDF pictures above this resolution are downsampled...
    public let pdfDPIThreshold: Int
    /// ...to this resolution.
    public let pdfDPITarget: Int
    /// Movies: cap on the longest side, nil keeps the size.
    public let movieLongEdge: Int?
    public let crfH264: Int
    public let jpegStartQuality: Double
    public let guardMeanSSIM: Double
    public let guardWorstSSIM: Double
    public let movieGuardMean: Double
    public let movieGuardP5: Double
}

public struct ShrinkOptions: Sendable {
    public var level: Level
    /// nil saves next to the original.
    public var outputFolder: URL?
    public init(level: Level = .balanced, outputFolder: URL? = nil) {
        self.level = level
        self.outputFolder = outputFolder
    }
}
