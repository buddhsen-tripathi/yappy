import CryptoKit
import Foundation
import Testing
@testable import Yappy

/// The download, served from file:// URLs: files land checked and in place, damage is refused, and a
/// half-written file is finished rather than trusted.
@Suite("Model download")
struct ModelDownloadTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "yappy-dl-\(UUID().uuidString)")

    func release(_ files: [String: Data], hashes: [String: String] = [:]) throws -> ModelRelease {
        let served = root.appending(path: "served/m")
        var entries: [ModelRelease.File] = []
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            let url = served.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            entries.append(.init(path: path, bytes: Int64(data.count), sha256: hashes[path] ?? sha))
        }
        return ModelRelease(name: "m", baseURL: served.appending(path: ""), files: entries)
    }

    @Test func downloadsVerifiesAndMovesIntoPlace() async throws {
        let big = Data((0..<3_000_000).map { UInt8($0 % 251) })
        let r = try release(["a.json": Data("{}".utf8), "Enc.mlmodelc/weights/weight.bin": big])
        let dest = root.appending(path: "models")
        let out = try await ModelDownload.run(r, into: dest)
        #expect(try Data(contentsOf: out.appending(path: "Enc.mlmodelc/weights/weight.bin")) == big)
        #expect(!FileManager.default.fileExists(atPath: dest.appending(path: ".m.partial").path))
    }

    @Test func aFileThatDoesNotMatchIsRefused() async throws {
        let r = try release(["a.bin": Data([1, 2, 3])], hashes: ["a.bin": String(repeating: "0", count: 64)])
        let dest = root.appending(path: "models")
        await #expect(throws: ModelDownloadError.self) { _ = try await ModelDownload.run(r, into: dest) }
        #expect(!FileManager.default.fileExists(atPath: dest.appending(path: "m").path))
    }

    @Test func aHalfWrittenFileIsFinished() async throws {
        let data = Data((0..<500_000).map { UInt8($0 % 7) })
        let r = try release(["w.bin": data])
        let dest = root.appending(path: "models")
        let partial = dest.appending(path: ".m.partial")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        try data.prefix(200_000).write(to: partial.appending(path: "w.bin"))
        let out = try await ModelDownload.run(r, into: dest)
        #expect(try Data(contentsOf: out.appending(path: "w.bin")) == data)
    }

    @Test func diveNeedsTheCompleteModel() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let release = Gemma.release
        let folder = root.appending(path: release.name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: release.files[0].path)
        try Data([0]).write(to: url)
        #expect(Gemma.installed(in: root) == nil)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(release.bytes))
        try file.close()
        #expect(Gemma.installed(in: root) == url)
    }

    /// Opt in with an empty or resumable test folder. Fetches and verifies the full 3.35 GB file.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_CHECK_DIVE_DOWNLOAD"] != nil))
    func publishedDiveMatchesThePins() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["YAPPY_CHECK_DIVE_DOWNLOAD"])
        let folder = URL(filePath: path)
        _ = try await ModelDownload.run(Gemma.release, into: folder)
        #expect(Gemma.installed(in: folder) != nil)
    }

    /// The published release, end to end: every pinned file fetched and checked. Off by default (446 MB):
    /// YAPPY_CHECK_MODEL=1 swift test --filter publishedRelease   (YAPPY_CHECK_MODEL=<base URL> for a mirror)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_CHECK_MODEL"] != nil))
    func publishedReleaseMatchesThePins() async throws {
        var release = ModelRelease.current
        if let base = ProcessInfo.processInfo.environment["YAPPY_CHECK_MODEL"], base.hasPrefix("http"),
           let url = URL(string: base.hasSuffix("/") ? base : base + "/") {
            release = ModelRelease(name: release.name, baseURL: url, files: release.files)
        }
        let out = try await ModelDownload.run(release, into: root)
        #expect(try ModelBundle(url: out).vocabulary.count > 8000)
        try? FileManager.default.removeItem(at: root)
    }
}


@Suite("Update check")
struct UpdateCheckTests {
    @Test func comparesVersionsNumberByNumber() {
        #expect(UpdateCheck.isNewer("0.1.2", than: "0.1.1"))
        #expect(UpdateCheck.isNewer("0.1.10", than: "0.1.9"))
        #expect(UpdateCheck.isNewer("0.2", than: "0.1.9"))
        #expect(!UpdateCheck.isNewer("0.1.1", than: "0.1.1"))
        #expect(!UpdateCheck.isNewer("0.1", than: "0.1.0"))
        #expect(!UpdateCheck.isNewer("0.1.1", than: "0.1.2"))
    }

    @Test func olderPreferencesCheckForUpdates() throws {
        let prefs = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        #expect(prefs.checkForUpdates)
    }
}
