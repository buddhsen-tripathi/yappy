import CryptoKit
import Foundation

/// A model bundle as published on models.heyyappy.com. Every file's size and SHA-256 is pinned in the app
/// (`ModelRelease+Current.swift`, written by `tools/model_release.py`), so a file the server sends that
/// doesn't match is refused: the CDN can deliver the model, never change it.
struct ModelRelease: Sendable {
    struct File: Sendable {
        let path: String
        let bytes: Int64
        let sha256: String
    }

    let name: String
    let baseURL: URL
    let files: [File]

    var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
}

enum ModelDownloadError: LocalizedError {
    case http(Int, String)
    case checksum(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let path): "The download server answered \(code) for \(path)."
        case .checksum(let path): "\(path) arrived damaged. Try again."
        }
    }
}

enum ModelDownload {
    /// The folder the app installs models into (one of the places `ModelBundle` looks).
    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Yappy/Models")
    }

    /// Downloads `release` into `<folder>/<name>` and returns that folder. Files go to a hidden
    /// `.<name>.partial` folder first; an interrupted download resumes from what is there, and the
    /// folder is moved into place only once every file has checked out. `progress` gets bytes done.
    static func run(_ release: ModelRelease, into folder: URL = modelsFolder,
                    progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> URL {
        let fm = FileManager.default
        let target = folder.appending(path: release.name)
        let partial = folder.appending(path: ".\(release.name).partial")
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in release.files {
            try Task.checkCancellation()
            let dest = partial.appending(path: file.path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = done
            try await FileFetch(url: release.baseURL.appending(path: file.path), to: dest, expected: file)
                .run { progress(base + $0) }
            done += file.bytes
        }
        try Task.checkCancellation()
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.moveItem(at: partial, to: target)
        progress(done)
        return target
    }
}

/// One file: resumes from the bytes already on disk with a Range request, hashes as it writes, and
/// checks size and SHA-256 at the end. Its state is touched only on the session's serial queue.
private final class FileFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let url: URL
    private let dest: URL
    private let expected: ModelRelease.File
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var written: Int64 = 0
    private var failure: Error?
    private var onBytes: (@Sendable (Int64) -> Void)?
    private var continuation: CheckedContinuation<Void, Error>?

    init(url: URL, to dest: URL, expected: ModelRelease.File) {
        self.url = url
        self.dest = dest
        self.expected = expected
    }

    func run(onBytes: @escaping @Sendable (Int64) -> Void) async throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dest.path) { fm.createFile(atPath: dest.path, contents: nil) }
        let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0
        if size > expected.bytes { try Data().write(to: dest) }
        written = try hashExisting()
        onBytes(written)
        if written == expected.bytes { return try check() }

        self.onBytes = onBytes
        handle = try FileHandle(forWritingTo: dest)
        try handle?.seekToEnd()
        var ranged = URLRequest(url: url)
        if written > 0 { ranged.setValue("bytes=\(written)-", forHTTPHeaderField: "Range") }
        let request = ranged
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                queue.addOperation {
                    self.continuation = c
                    session.dataTask(with: request).resume()
                }
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
        try check()
    }

    /// Bytes already on disk, fed to the hasher.
    private func hashExisting() throws -> Int64 {
        let reader = try FileHandle(forReadingFrom: dest)
        defer { try? reader.close() }
        var total: Int64 = 0
        while let chunk = try reader.read(upToCount: 4 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
            total += Int64(chunk.count)
        }
        return total
    }

    private func check() throws {
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard written == expected.bytes, digest == expected.sha256 else {
            try? FileManager.default.removeItem(at: dest)  // a bad file is not resumed
            throw ModelDownloadError.checksum(expected.path)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200  // file:// (tests) has no status
        if code == 200, written > 0 {  // the server sent the whole file: start it over
            try? handle?.truncate(atOffset: 0)
            hasher = SHA256()
            written = 0
        } else if code != 200, code != 206 {
            failure = ModelDownloadError.http(code, expected.path)
            return completionHandler(.cancel)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            guard data.count <= expected.bytes - written else { throw ModelDownloadError.checksum(expected.path) }
            try handle?.write(contentsOf: data)
        } catch {
            failure = error
            return dataTask.cancel()
        }
        hasher.update(data: data)
        written += Int64(data.count)
        onBytes?(written)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        if let error = failure ?? error { continuation?.resume(throwing: error) } else { continuation?.resume() }
        continuation = nil
    }
}
