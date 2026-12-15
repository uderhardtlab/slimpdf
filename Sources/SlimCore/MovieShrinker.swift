import CoreGraphics
import Foundation

/// What ffprobe says about a movie file.
public struct MovieProbe: Sendable, Equatable {
    /// Size as shown, after any rotation flag.
    public var width: Int
    public var height: Int
    public var fps: Double
    public var duration: Double
    public var codec: String
    public var pixelFormat: String
    /// Bits per second of the picture track.
    public var bitRate: Int64
    public var videoStreams: Int
    public var hasAudio: Bool
    public var audioCodec: String?
    public var colorTransfer: String?
    /// True when Slim wrote this movie in an earlier run.
    public var madeBySlim: Bool
    /// The colour labels the file carries. nil where it says nothing, which leaves players guessing.
    public var colorSpace: String? = nil
    public var colorPrimaries: String? = nil
    /// True when Apple's reader says the movie carries transparency that the pixel format does not show (HEVC with alpha).
    public var alphaLayer: Bool = false
    /// True when every picture is made of two half-pictures from different moments (interlaced video).
    public var interlaced: Bool = false

    public var hasAlpha: Bool {
        let p = pixelFormat
        return alphaLayer || p.hasPrefix("yuva") || p.hasPrefix("gbrap") || p.hasPrefix("ya")
            || ["rgba", "bgra", "argb", "abgr"].contains { p.hasPrefix($0) }
    }
    public var isTenBit: Bool { ["p10", "p12", "p14", "p16", "48", "64"].contains { pixelFormat.contains($0) } }
    public var isHDR: Bool { colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67" }
    public var isRGB: Bool {
        ["rgb", "bgr", "gbr", "argb", "abgr", "0rgb", "0bgr", "pal8"].contains { pixelFormat.hasPrefix($0) }
    }
}

public enum MovieTarget: Sendable, Equatable {
    /// H.264, 8-bit 4:2:0, .mp4, AAC sound. Plays in PowerPoint on Mac and Windows.
    case powerpoint
    /// H.264 in the container the file already has ("mp4", "m4v" or "mov"), because Keynote files keep their names.
    case keynote(container: String)

    var fileExtension: String {
        switch self {
        case .powerpoint: return "mp4"
        case .keynote(let c): return c
        }
    }
    var muxer: String {
        switch self {
        case .powerpoint: return "mp4"
        case .keynote(let c): return c == "mov" ? "mov" : "mp4"
        }
    }
}

public struct MovieScore: Sendable, Equatable {
    /// Average frame similarity.
    public let mean: Double
    /// The 5th percentile frame: nearly the worst frame.
    public let p5: Double
    public init(mean: Double, p5: Double) { self.mean = mean; self.p5 = p5 }
}

public enum MovieShrinker {
    /// Below this many bits per pixel per frame a movie that needs no downscale is left alone (docs/findings.md, S2).
    static let efficientBitsPerPixel = 0.05
    static let marker = "slim crf"

    public static func probe(_ url: URL, tools: Tools) throws -> MovieProbe {
        let r = try ProcessRunner.run(tools.ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path])
        guard r.status == 0, let root = try? JSONSerialization.jsonObject(with: r.stdout) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]] else {
            throw SlimError.toolFailed("ffprobe could not read \(url.lastPathComponent): \(r.stderr.suffix(200))")
        }
        let format = root["format"] as? [String: Any] ?? [:]
        let videos = streams.filter {
            ($0["codec_type"] as? String) == "video" && (($0["disposition"] as? [String: Any])?["attached_pic"] as? Int ?? 0) == 0
        }
        guard let v = videos.first, let cw = v["width"] as? Int, let ch = v["height"] as? Int, cw > 0, ch > 0 else {
            throw SlimError.toolFailed("no picture track in \(url.lastPathComponent)")
        }
        func number(_ any: Any?) -> Double? {
            if let s = any as? String { return Double(s) }
            return (any as? NSNumber)?.doubleValue
        }
        func rate(_ any: Any?) -> Double? {
            guard let s = any as? String else { return nil }
            let parts = s.split(separator: "/").compactMap { Double($0) }
            if parts.count == 2, parts[1] > 0, parts[0] > 0 { return parts[0] / parts[1] }
            return parts.count == 1 && parts[0] > 0 ? parts[0] : nil
        }
        var rotation = 0.0
        if let side = v["side_data_list"] as? [[String: Any]] {
            for s in side { if let rot = number(s["rotation"]) { rotation = rot } }
        }
        if let tags = v["tags"] as? [String: Any], let rot = number(tags["rotate"]) { rotation = rot }
        let turned = Int(abs(rotation).rounded()) % 180 == 90
        let duration = number(format["duration"]) ?? number(v["duration"]) ?? 0
        let fileBytes = Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
        let bitRate = number(v["bit_rate"]) ?? number(format["bit_rate"]) ?? (duration > 0 ? fileBytes * 8 / duration : 0)
        let audio = streams.first { ($0["codec_type"] as? String) == "audio" }
        let tags = (format["tags"] as? [String: Any]) ?? [:]
        let comment = tags.first { $0.key.lowercased().hasSuffix("comment") }?.value as? String ?? ""
        func label(_ any: Any?) -> String? {
            guard let s = any as? String, !s.isEmpty, s != "unknown", s != "unspecified" else { return nil }
            return s
        }
        var probe = MovieProbe(width: turned ? ch : cw, height: turned ? cw : ch,
                          fps: rate(v["avg_frame_rate"]) ?? rate(v["r_frame_rate"]) ?? 0,
                          duration: duration,
                          codec: v["codec_name"] as? String ?? "",
                          pixelFormat: v["pix_fmt"] as? String ?? "",
                          bitRate: Int64(bitRate),
                          videoStreams: videos.count,
                          hasAudio: audio != nil,
                          audioCodec: audio?["codec_name"] as? String,
                          colorTransfer: label(v["color_transfer"]),
                          madeBySlim: comment.hasPrefix(marker),
                          colorSpace: label(v["color_space"]),
                          colorPrimaries: label(v["color_primaries"]))
        if !probe.hasAlpha { probe.alphaLayer = AppleReader.containsAlpha(url) }
        probe.interlaced = ["tt", "bb", "tb", "bt"].contains(v["field_order"] as? String ?? "")
        return probe
    }

    /// A movie that is shown small is never scaled below this on its long side.
    static let shownFloor = 640.0

    /// The size to encode at: the longest side capped to the level's limit and, when the size the movie is
    /// shown at is known, no larger than needed to cover that. Aspect kept, even numbers, never upscaled.
    ///
    /// - Parameter shown: the pixel size of the frame the movie plays in, at the level's pixels per inch.
    public static func targetSize(_ p: MovieProbe, level: Level, shown: CGSize? = nil) -> (w: Int, h: Int) {
        let w = Double(p.width), h = Double(p.height)
        var scale = 1.0
        if let cap = level.settings.movieLongEdge, max(w, h) > Double(cap) { scale = Double(cap) / max(w, h) }
        if let shown, shown.width > 0, shown.height > 0, w > 0, h > 0 {
            let cover = max(Double(shown.width) / w, Double(shown.height) / h)
            let s = max(cover, shownFloor / max(w, h))
            if s <= 0.9 { scale = min(scale, s) }       // under 10 percent to gain: keep the size
        }
        func even(_ v: Double) -> Int { max(2, Int((v + 1e-6).rounded(.down)) / 2 * 2) }
        return (even(w * scale), even(h * scale))
    }

    public static func shouldAttempt(_ p: MovieProbe, target: MovieTarget, level: Level, shown: CGSize? = nil) -> Bool {
        // Interlaced video would need its half-pictures taken apart first; scaled as it is, they smear together.
        guard p.videoStreams == 1, !p.hasAlpha, !p.isHDR, !p.madeBySlim, !p.interlaced,
              p.width > 0, p.height > 0, p.fps > 0, p.duration > 0 else { return false }
        let t = targetSize(p, level: level, shown: shown)
        let downscale = t.w < p.width - 1 || t.h < p.height - 1
        if downscale { return true }
        let bitsPerPixel = Double(p.bitRate) / (Double(p.width * p.height) * p.fps)
        return bitsPerPixel >= efficientBitsPerPixel
    }

    public static func arguments(input: URL, output: URL, probe: MovieProbe, target: MovieTarget, level: Level) -> [String] {
        arguments(input: input, output: output, probe: probe, target: target, crf: level.settings.crfH264, size: targetSize(probe, level: level))
    }

    static func arguments(input: URL, output: URL, probe p: MovieProbe, target: MovieTarget, crf: Int, size: (w: Int, h: Int)) -> [String] {
        var a = ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", input.path,
                 "-map", "0:v:0", "-map", "0:a:0?", "-map_metadata", "0"]
        if let vf = filterChain(p, size) { a += ["-vf", vf] }
        a += ["-c:v", "libx264", "-preset", "slow", "-crf", String(crf), "-pix_fmt", "yuv420p"]
        if p.hasAudio { a += p.audioCodec == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "128k"] }
        else { a += ["-c:a", "aac", "-b:a", "128k"] }     // no effect without a sound track
        a += ["-metadata", "comment=\(marker) \(crf)", "-movflags", "+faststart", "-f", target.muxer, output.path]
        return a
    }

    /// Apple's reader takes a movie without colour labels for HD (BT.709) when it is wider than 704 or higher
    /// than 576, and for SD (BT.601) otherwise. Measured, see docs/findings.md.
    static func assumedHD(_ p: MovieProbe) -> Bool { p.width > 704 || p.height > 576 }

    /// Labels the copy must carry so that it is drawn like the original. The labels ride on the frames;
    /// as output options ffmpeg would change the pixel values instead. nil = the movie's own labels pass through.
    private static func labelFilter(_ p: MovieProbe) -> String? {
        // RGB pixels are screen values: the HD matrix, and the sRGB brightness curve so mid-tones stay put.
        if p.isRGB { return "setparams=colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1" }
        // An unlabelled HD movie made smaller would be taken for SD and drawn in other colours: say what it is.
        // An unlabelled SD movie never grows, so it is still taken for SD.
        guard p.colorSpace == nil, assumedHD(p) else { return nil }
        var parts = ["colorspace=bt709"]
        if p.colorPrimaries == nil { parts.append("color_primaries=bt709") }
        if p.colorTransfer == nil { parts.append("color_trc=bt709") }
        return "setparams=" + parts.joined(separator: ":")
    }

    /// For RGB pictures. Without the two extra flags ffmpeg takes a shortcut for some RGB layouts when the size is
    /// kept, which reads colour from every second line only and tints fine detail.
    static let rgbFlags = "lanczos+accurate_rnd+full_chroma_int"

    /// nil when the frames can go to the encoder as they are.
    private static func filterChain(_ p: MovieProbe, _ size: (w: Int, h: Int)) -> String? {
        var chain: [String] = []
        if p.isRGB {
            // Convert RGB with a stated matrix, so players and our own check agree on the colours.
            chain += ["scale=\(size.w):\(size.h):flags=\(rgbFlags):out_color_matrix=bt709:out_range=tv", "format=yuv420p"]
        } else if size.w != p.width || size.h != p.height {
            chain.append("scale=\(size.w):\(size.h):flags=lanczos")
        }
        if let labels = labelFilter(p) { chain.append(labels) }
        return chain.isEmpty ? nil : chain.joined(separator: ",")
    }

    // MARK: Drawn colours

    typealias DrawnCheck = (_ source: URL, _ encoded: URL, _ probe: MovieProbe, _ size: (w: Int, h: Int)) -> DrawnDifference?

    /// Three frames spread over the movie, by number.
    static func checkFrames(_ p: MovieProbe) -> [Int] {
        let count = max(1, Int((p.duration * p.fps).rounded()))
        var picked: [Int] = []
        for part in [0.15, 0.5, 0.85] {
            let frame = min(count - 1, Int(Double(count) * part))
            if !picked.contains(frame) { picked.append(frame) }
        }
        return picked
    }

    typealias FrameDrawer = (_ url: URL, _ seconds: [Double]) -> [DrawnFrame?]

    /// How far apart the original and the copy are drawn on a Mac.
    /// The frame-by-frame score compares stored numbers; this compares what reaches the screen, which also depends on
    /// colour labels. nil when it cannot be told: Apple's reader cannot open one of the two.
    static func drawnDifference(source: URL, encoded: URL, probe p: MovieProbe, size: (w: Int, h: Int), tools: Tools,
                                draw: FrameDrawer = AppleReader.frames) -> DrawnDifference? {
        guard p.fps > 0 else { return nil }
        let numbers = checkFrames(p)
        var originals: [DrawnFrame] = []
        for (number, frame) in zip(numbers, draw(source, numbers.map { (Double($0) + 0.5) / p.fps })) {
            if let frame { originals.append(frame); continue }
            // Seen in real decks: movies where Apple's reader can only draw some frames. A neighbour serves as well.
            for step in [-1, 1, -2, 2, -3, 3] where number + step >= 0 {
                if let near = draw(source, [(Double(number + step) + 0.5) / p.fps]).first ?? nil { originals.append(near); break }
            }
        }
        if originals.isEmpty {
            // An RGB movie the reader cannot open (a raw AVI) still has pixels that are known exactly.
            guard p.isRGB, let stored = storedCells(of: source, frames: numbers, fps: p.fps, size: size, tools: tools) else { return nil }
            originals = zip(numbers, stored).map { DrawnFrame(time: Double($0) / p.fps, cells: $1) }
        }
        var before: [[Double]] = [], after: [[Double]] = []
        for original in originals {
            // The copy's clock can be a frame or two off where frame timing is uneven. Moving content would then
            // look like a difference, so the neighbours are tried too. A colour difference is in all of them.
            var best: (cells: [Double], apart: DrawnDifference)?
            for step in [0.0, -1, 1, -2, 2] {
                let moment = original.time + (step + 0.4) / p.fps
                guard moment >= 0, let copy = draw(encoded, [moment]).first ?? nil,
                      let apart = AppleReader.difference([original.cells], [copy.cells]) else { continue }
                if best == nil || apart.worstCell < best!.apart.worstCell { best = (copy.cells, apart) }
                if apart.isSame { break }
            }
            guard let best else { return nil }
            before.append(original.cells)
            after.append(best.cells)
        }
        return AppleReader.difference(before, after)
    }

    /// Like `AppleReader.cells`, but from the stored RGB pixels: read with ffmpeg at the copy's size, then put
    /// through the same drawing. For RGB movies Apple can open, the two agree.
    static func storedCells(of url: URL, frames: [Int], fps: Double, size: (w: Int, h: Int), tools: Tools) -> [[Double]]? {
        guard fps > 0, size.w > 0, size.h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var all: [[Double]] = []
        for frame in frames {
            // Half a frame early: the first frame at or after that moment is the one wanted.
            let start = max(0, (Double(frame) - 0.5) / fps)
            guard let run = try? ProcessRunner.run(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-ss", String(format: "%.6f", start),
                                                                  "-i", url.path, "-frames:v", "1",
                                                                  "-vf", "scale=\(size.w):\(size.h):flags=\(rgbFlags)", "-pix_fmt", "rgb24",
                                                                  "-f", "rawvideo", "-"]),
                  run.status == 0, run.stdout.count == size.w * size.h * 3,
                  let provider = CGDataProvider(data: run.stdout as CFData),
                  let image = CGImage(width: size.w, height: size.h, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: size.w * 3,
                                      space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  let means = AppleReader.cellMeans(of: image) else { return nil }
            all.append(means)
        }
        return all
    }

    public static func passes(_ s: MovieScore, _ level: Level) -> Bool {
        s.mean >= level.settings.movieGuardMean && s.p5 >= level.settings.movieGuardP5
    }

    /// Frame similarity of `encoded` against `source` scaled to the same size, on every 5th frame.
    public static func score(encoded: URL, source: URL, size: (w: Int, h: Int), tools: Tools,
                             isRGB: Bool = false, isCancelled: @Sendable () -> Bool) throws -> MovieScore {
        let stats = FileManager.default.temporaryDirectory.appendingPathComponent("slim-\(UUID().uuidString).ssim")
        defer { try? FileManager.default.removeItem(at: stats) }
        let scale = isRGB ? "flags=\(rgbFlags):out_color_matrix=bt709:out_range=tv" : "flags=lanczos"
        let pick = "select='not(mod(n\\,5))'"
        // The stored numbers are compared. With different colour labels on the two sides ffmpeg would convert one
        // of them first and report a difference that is not in the file, so both sides get the same label.
        let same = "setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709"
        let graph = "[1:v]scale=\(size.w):\(size.h):\(scale),format=yuv420p,\(same),\(pick)[ref];"
            + "[0:v]format=yuv420p,\(same),\(pick)[enc];[enc][ref]ssim=stats_file=\(stats.path)"
        try ProcessRunner.check(tools.ffmpeg, ["-hide_banner", "-nostdin", "-v", "error", "-i", encoded.path, "-i", source.path,
                                              "-lavfi", graph, "-an", "-f", "null", "-"], isCancelled: isCancelled)
        let text = (try? String(contentsOf: stats, encoding: .utf8)) ?? ""
        var values: [Double] = []
        for line in text.split(separator: "\n") {
            guard let r = line.range(of: "All:") else { continue }
            if let v = Double(line[r.upperBound...].prefix { $0 != " " }) { values.append(v) }
        }
        guard !values.isEmpty else { throw SlimError.toolFailed("no frames could be compared") }
        values.sort()
        return MovieScore(mean: values.reduce(0, +) / Double(values.count), p5: values[Int(Double(values.count - 1) * 0.05)])
    }

    typealias Scorer = (_ encoded: URL, _ source: URL, _ probe: MovieProbe, _ size: (w: Int, h: Int)) throws -> MovieScore

    /// The encoder settings (CRF, lower is finer) tried in turn until one passes the quality check.
    static func qualitySteps(_ level: Level) -> [Int] { [level.settings.crfH264, level.settings.crfH264 - 3] }
    /// One more, finer try is made when the last regular try failed the quality check at no more than this share of
    /// the original's bytes: the next step is about 1.5 times as large, so it can still be a real gain.
    /// Seen with grainy microscope movies played in a small frame (docs/findings.md, "Keynote layout").
    static let roomForAFinerTry = 0.5

    /// Re-encodes one movie into `folder`. nil means "leave it alone": not a readable movie, transparency,
    /// several picture tracks, HDR, already efficient, the quality check failed on every try, drawn in other colours
    /// than the original, or not at least 10 percent smaller.
    /// Throws only `.cancelled`.
    public static func shrink(_ url: URL, target: MovieTarget, level: Level, tools: Tools, into folder: URL, shown: CGSize? = nil,
                              isCancelled: @Sendable @escaping () -> Bool) throws -> URL? {
        try shrink(url, target: target, level: level, tools: tools, into: folder, shown: shown, isCancelled: isCancelled, score: nil)
    }

    static func shrink(_ url: URL, target: MovieTarget, level: Level, tools: Tools, into folder: URL, shown: CGSize? = nil,
                       isCancelled: @Sendable @escaping () -> Bool, score: Scorer?, drawn: DrawnCheck? = nil) throws -> URL? {
        guard let p = try? probe(url, tools: tools), shouldAttempt(p, target: target, level: level, shown: shown) else { return nil }
        let size = targetSize(p, level: level, shown: shown)
        let sourceBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let out = folder.appendingPathComponent("\(UUID().uuidString).\(target.fileExtension)")
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: out) } }

        var steps = qualitySteps(level)
        let regular = steps.count
        var next = 0
        while next < steps.count {
            let crf = steps[next]
            next += 1
            try? FileManager.default.removeItem(at: out)
            let run = try ProcessRunner.run(tools.ffmpeg, arguments(input: url, output: out, probe: p, target: target, crf: crf, size: size),
                                            isCancelled: isCancelled)
            guard run.status == 0, FileManager.default.fileExists(atPath: out.path) else { return nil }
            let s: MovieScore
            do {
                s = try score?(out, url, p, size)
                    ?? Self.score(encoded: out, source: url, size: size, tools: tools, isRGB: p.isRGB, isCancelled: isCancelled)
            } catch SlimError.cancelled { throw SlimError.cancelled } catch { return nil }
            let newBytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? Int.max
            guard passes(s, level) else {
                // Not good enough, yet far smaller than the original: the same check gets one finer try.
                if next == regular, Double(newBytes) <= roomForAFinerTry * Double(sourceBytes) { steps.append(crf - 3) }
                continue
            }
            // Drawn in other colours or brightness than the original: no setting of ours mends that, so leave the movie alone.
            let apart = drawn != nil ? drawn!(url, out, p, size) : drawnDifference(source: url, encoded: out, probe: p, size: size, tools: tools)
            if let apart, !apart.isSame { return nil }
            guard Double(newBytes) <= 0.9 * Double(sourceBytes) else { return nil }
            keep = true
            return out
        }
        return nil
    }
}
