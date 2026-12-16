import Foundation

/// How strongly Slim shrinks. Values come from the design (section 9) as amended by docs/findings.md.
/// The first three keep a file looking the same. `smallest` is for files that are already tightly packed:
/// it accepts loss that can be seen (design, section 19).
public enum Level: String, CaseIterable, Sendable {
    case gentle, balanced, strong, smallest

    public var settings: LevelSettings {
        switch self {
        case .gentle:
            return LevelSettings(pptxPPI: 300, keynoteLongEdge: 3840, pdfDPIThreshold: 450, pdfDPITarget: 300,
                                 movieLongEdge: nil, crfH264: 18, jpegStartQuality: 0.90,
                                 guardMeanSSIM: 0.985, guardWorstSSIM: 0.95, movieGuardMean: 0.985, movieGuardP5: 0.975,
                                 pageDPI: 150, pageMean: 0.96, pageWorst: 0.80, sameSizeJPEGBitsPerPixel: 2.5)
        case .balanced:
            return LevelSettings(pptxPPI: 220, keynoteLongEdge: 2880, pdfDPIThreshold: 300, pdfDPITarget: 200,
                                 movieLongEdge: 1920, crfH264: 21, jpegStartQuality: 0.82,
                                 guardMeanSSIM: 0.975, guardWorstSSIM: 0.92, movieGuardMean: 0.975, movieGuardP5: 0.96,
                                 pageDPI: 150, pageMean: 0.96, pageWorst: 0.80, sameSizeJPEGBitsPerPixel: 2.5)
        case .strong:
            return LevelSettings(pptxPPI: 150, keynoteLongEdge: 1920, pdfDPIThreshold: 225, pdfDPITarget: 150,
                                 movieLongEdge: 1280, crfH264: 24, jpegStartQuality: 0.72,
                                 guardMeanSSIM: 0.96, guardWorstSSIM: 0.88, movieGuardMean: 0.96, movieGuardP5: 0.94,
                                 pageDPI: 75, pageMean: 0.96, pageWorst: 0.80, sameSizeJPEGBitsPerPixel: 2.5)
        case .smallest:
            return LevelSettings(pptxPPI: 110, keynoteLongEdge: 1440, pdfDPIThreshold: 165, pdfDPITarget: 110,
                                 movieLongEdge: 960, crfH264: 27, jpegStartQuality: 0.62,
                                 guardMeanSSIM: 0.93, guardWorstSSIM: 0.78, movieGuardMean: 0.94, movieGuardP5: 0.90,
                                 pageDPI: 50, pageMean: 0.96, pageWorst: 0.78, sameSizeJPEGBitsPerPixel: 1.0)
        }
    }

    /// The name on the level picker.
    public var title: String {
        switch self {
        case .gentle: return "Gentle"
        case .balanced: return "Balanced"
        case .strong: return "Strong"
        case .smallest: return "Smallest"
        }
    }

    /// The next gentler level, or nil for the gentlest.
    public var gentler: Level? {
        guard let i = Level.allCases.firstIndex(of: self), i > 0 else { return nil }
        return Level.allCases[i - 1]
    }

    /// What the user should know before picking the level. nil for the levels that keep a file looking the same.
    public var caution: String? {
        self == .smallest ? "Pictures get softer. Tiny text inside pictures can become unreadable." : nil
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
    /// PDF pages are compared at this many pixels per inch. A level that gives sharpness away looks from further
    /// off, so that it is judged on what it promises to keep: the same picture, softer. Damage still shows.
    public let pageDPI: Int
    /// PDF pages: how alike a page of the copy must look to the original's, on average and at its worst spot.
    public let pageMean: Double
    public let pageWorst: Double
    /// A JPEG in a PDF that keeps its pixels is saved again only when it holds at least this many bits per pixel.
    public let sameSizeJPEGBitsPerPixel: Double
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
