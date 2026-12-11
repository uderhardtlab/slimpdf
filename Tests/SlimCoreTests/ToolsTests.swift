import Foundation
import Testing
@testable import SlimCore

@Suite struct ToolsTests {
    private func fakeTools(in dir: URL) {
        for n in ["ffmpeg", "ffprobe", "mutool"] {
            let u = dir.appendingPathComponent(n)
            try! Data("#!/bin/sh\n".utf8).write(to: u)
            try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        }
    }

    @Test func testLookupOrder() throws {
        let t = TempDir()
        let bundleBin = t.sub("App/Resources/bin"), envDir = t.sub("env"), vendor = t.sub("cwd/Vendor/bin"), brew = t.sub("brew")
        let cwd = t.url.appendingPathComponent("cwd")
        fakeTools(in: brew)
        func locate(env: [String: String] = [:]) throws -> Tools {
            try Tools.locate(bundleResources: t.url.appendingPathComponent("App/Resources"), env: env, cwd: cwd, fallbackDirs: [brew])
        }
        #expect(try locate().ffmpeg.deletingLastPathComponent().path == brew.path)
        fakeTools(in: vendor)
        #expect(try locate().mutool.deletingLastPathComponent().path == vendor.path)
        fakeTools(in: envDir)
        #expect(try locate(env: ["SLIM_TOOLS_DIR": envDir.path]).ffprobe.deletingLastPathComponent().path == envDir.path)
        fakeTools(in: bundleBin)
        #expect(try locate(env: ["SLIM_TOOLS_DIR": envDir.path]).ffmpeg.deletingLastPathComponent().path == bundleBin.path)
    }

    @Test func testMissingToolsThrow() {
        let t = TempDir()
        #expect(throws: SlimError.self) {
            try Tools.locate(bundleResources: nil, env: [:], cwd: t.url, fallbackDirs: [t.url])
        }
    }

    @Test func testProcessRunnerReturnsOutputAndStatus() throws {
        let r = try ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "printf hello; printf oops 1>&2; exit 3"], isCancelled: { false })
        #expect(r.status == 3)
        #expect(String(decoding: r.stdout, as: UTF8.self) == "hello")
        #expect(r.stderr == "oops")
    }

    @Test func testProcessRunnerHandlesLargeOutput() throws {
        let r = try ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "head -c 3000000 /dev/zero"], isCancelled: { false })
        #expect(r.stdout.count == 3_000_000)
    }

    @Test func testProcessRunnerCancels() {
        let start = Date()
        #expect(throws: SlimError.cancelled) {
            try ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], isCancelled: { Date().timeIntervalSince(start) > 0.3 })
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }
}
