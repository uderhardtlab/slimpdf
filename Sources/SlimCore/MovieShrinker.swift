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

    public var hasAlpha: Bool {
        let p = pixelFormat
        return p.hasPrefix("yuva") || p.hasPrefix("gbrap") || p.hasPrefix("ya")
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
        return MovieProbe(width: turned ? ch : cw, height: turned ? cw : ch,
                          fps: rate(v["avg_frame_rate"]) ?? rate(v["r_frame_rate"]) ?? 0,
                          duration: duration,
                          codec: v["codec_name"] as? String ?? "",
                          pixelFormat: v["pix_fmt"] as? String ?? "",
                          bitRate: Int64(bitRate),
                          videoStreams: videos.count,
                          hasAudio: audio != nil,
                          audioCodec: audio?["codec_name"] as? String,
                          colorTransfer: v["color_transfer"] as? String,
                          madeBySlim: comment.hasPrefix(marker))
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
        guard p.videoStreams == 1, !p.hasAlpha, !p.isHDR, !p.madeBySlim,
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
        if let vf = scaleFilter(p, size) { a += ["-vf", vf] }
        a += ["-c:v", "libx264", "-preset", "slow", "-crf", String(crf), "-pix_fmt", "yuv420p"]
        if p.isRGB { a += ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709"] }
        if p.hasAudio { a += p.audioCodec == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "128k"] }
        else { a += ["-c:a", "aac", "-b:a", "128k"] }     // no effect without a sound track
        a += ["-metadata", "comment=\(marker) \(crf)", "-movflags", "+faststart", "-f", target.muxer, output.path]
        return a
    }

    /// nil when the frames can go to the encoder as they are.
    private static func scaleFilter(_ p: MovieProbe, _ size: (w: Int, h: Int)) -> String? {
        let resize = size.w != p.width || size.h != p.height
        if p.isRGB {
            // Convert RGB with a stated matrix, so players and our own check agree on the colours.
            return "scale=\(size.w):\(size.h):flags=lanczos:out_color_matrix=bt709:out_range=tv,format=yuv420p"
        }
        return resize ? "scale=\(size.w):\(size.h):flags=lanczos" : nil
    }

    public static func passes(_ s: MovieScore, _ level: Level) -> Bool {
        s.mean >= level.settings.movieGuardMean && s.p5 >= level.settings.movieGuardP5
    }

    /// Frame similarity of `encoded` against `source` scaled to the same size, on every 5th frame.
    public static func score(encoded: URL, source: URL, size: (w: Int, h: Int), tools: Tools,
                             isRGB: Bool = false, isCancelled: @Sendable () -> Bool) throws -> MovieScore {
        let stats = FileManager.default.temporaryDirectory.appendingPathComponent("slim-\(UUID().uuidString).ssim")
        defer { try? FileManager.default.removeItem(at: stats) }
        let matrix = isRGB ? ":out_color_matrix=bt709:out_range=tv" : ""
        let pick = "select='not(mod(n\\,5))'"
        let graph = "[1:v]scale=\(size.w):\(size.h):flags=lanczos\(matrix),format=yuv420p,\(pick)[ref];"
            + "[0:v]format=yuv420p,\(pick)[enc];[enc][ref]ssim=stats_file=\(stats.path)"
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

    /// Re-encodes one movie into `folder`. nil means "leave it alone": not a readable movie, transparency,
    /// several picture tracks, HDR, already efficient, the quality check failed twice, or not at least 10 percent smaller.
    /// Throws only `.cancelled`.
    public static func shrink(_ url: URL, target: MovieTarget, level: Level, tools: Tools, into folder: URL, shown: CGSize? = nil,
                              isCancelled: @Sendable @escaping () -> Bool) throws -> URL? {
        try shrink(url, target: target, level: level, tools: tools, into: folder, shown: shown, isCancelled: isCancelled, score: nil)
    }

    static func shrink(_ url: URL, target: MovieTarget, level: Level, tools: Tools, into folder: URL, shown: CGSize? = nil,
                       isCancelled: @Sendable @escaping () -> Bool, score: Scorer?) throws -> URL? {
        guard let p = try? probe(url, tools: tools), shouldAttempt(p, target: target, level: level, shown: shown) else { return nil }
        let size = targetSize(p, level: level, shown: shown)
        let sourceBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let out = folder.appendingPathComponent("\(UUID().uuidString).\(target.fileExtension)")
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: out) } }

        for attempt in 0..<2 {
            let crf = level.settings.crfH264 - 3 * attempt
            try? FileManager.default.removeItem(at: out)
            let run = try ProcessRunner.run(tools.ffmpeg, arguments(input: url, output: out, probe: p, target: target, crf: crf, size: size),
                                            isCancelled: isCancelled)
            guard run.status == 0, FileManager.default.fileExists(atPath: out.path) else { return nil }
            let s: MovieScore
            do {
                s = try score?(out, url, p, size)
                    ?? Self.score(encoded: out, source: url, size: size, tools: tools, isRGB: p.isRGB, isCancelled: isCancelled)
            } catch SlimError.cancelled { throw SlimError.cancelled } catch { return nil }
            guard passes(s, level) else { continue }
            let newBytes = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? Int.max
            guard Double(newBytes) <= 0.9 * Double(sourceBytes) else { return nil }
            keep = true
            return out
        }
        return nil
    }
}
