import Foundation

/// Where the packed engines live.
public struct Tools: Sendable, Equatable {
    public let ffmpeg: URL
    public let ffprobe: URL
    public let mutool: URL

    /// Looks in the app bundle first, then `SLIM_TOOLS_DIR`, then `Vendor/bin` under the current folder, then the fallbacks.
    public static func locate(bundleResources: URL? = Bundle.main.resourceURL,
                              env: [String: String] = ProcessInfo.processInfo.environment,
                              cwd: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                              fallbackDirs: [URL] = [URL(fileURLWithPath: "/opt/homebrew/bin")]) throws -> Tools {
        var dirs: [URL] = []
        if let r = bundleResources { dirs.append(r.appendingPathComponent("bin")) }
        if let e = env["SLIM_TOOLS_DIR"], !e.isEmpty { dirs.append(URL(fileURLWithPath: e)) }
        dirs.append(cwd.appendingPathComponent("Vendor/bin"))
        dirs.append(contentsOf: fallbackDirs)
        let fm = FileManager.default
        for dir in dirs {
            let urls = ["ffmpeg", "ffprobe", "mutool"].map { dir.appendingPathComponent($0) }
            if urls.allSatisfy({ fm.isExecutableFile(atPath: $0.path) }) {
                return Tools(ffmpeg: urls[0], ffprobe: urls[1], mutool: urls[2])
            }
        }
        throw SlimError.toolFailed("engines not found in: " + dirs.map(\.path).joined(separator: ", "))
    }
}

public enum ProcessRunner {
    /// Runs a program to the end and returns what it printed. Stops it and throws `.cancelled` when asked to.
    @discardableResult
    public static func run(_ exe: URL, _ args: [String], isCancelled: @Sendable () -> Bool = { false },
                           currentDirectory: URL? = nil) throws -> (status: Int32, stdout: Data, stderr: String) {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        if let cd = currentDirectory { p.currentDirectoryURL = cd }
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice
        let outBox = DataBox(), errBox = DataBox()
        let group = DispatchGroup()
        for (pipe, box) in [(outPipe, outBox), (errPipe, errBox)] {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                box.set(pipe.fileHandleForReading.readDataToEndOfFile())
                group.leave()
            }
        }
        do { try p.run() } catch { throw SlimError.toolFailed("could not start \(exe.lastPathComponent): \(error.localizedDescription)") }
        var cancelled = false
        while p.isRunning {
            if isCancelled() { cancelled = true; p.terminate(); break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        group.wait()
        if cancelled { throw SlimError.cancelled }
        return (p.terminationStatus, outBox.get(), String(decoding: errBox.get(), as: UTF8.self))
    }

    /// Runs a program and throws `.toolFailed` unless it exits with status 0.
    @discardableResult
    public static func check(_ exe: URL, _ args: [String], isCancelled: @Sendable () -> Bool = { false },
                             currentDirectory: URL? = nil) throws -> Data {
        let r = try run(exe, args, isCancelled: isCancelled, currentDirectory: currentDirectory)
        guard r.status == 0 else {
            throw SlimError.toolFailed("\(exe.lastPathComponent) exit \(r.status): \(r.stderr.suffix(400))")
        }
        return r.stdout
    }
}

private final class DataBox: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}
