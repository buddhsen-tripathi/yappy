import Foundation

/// Recent dictation audio, kept on this Mac only so a dictation can be replayed (and a correction
/// paired with what was actually said). One 16 kHz mono 16-bit WAV per dictation, named by its id,
/// with a `Note` beside it saying where it was said and what came of it; only the newest `limit` are kept.
struct ClipStore: Sendable {
    /// What the speech model heard and what Yappy did with it: with the audio, a ready-made example
    /// for the understanding model's eval (`python -m yappy.intent` reads these).
    struct Note: Codable, Equatable, Sendable {
        var at = Date()
        var app: String?
        var bundleID: String?
        var profile: AppProfile = .other  // how Yappy read the app: chat, mail, terminal, other
        var heard: String
        var typed: String
        var actions: [String]
        var previous: String?  // the dictation just before, while it could still be changed by voice
    }

    static let limit = 50

    let directory: URL

    static var defaultDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Yappy/clips", directoryHint: .isDirectory)
    }

    init(directory: URL = ClipStore.defaultDirectory) {
        self.directory = directory
    }

    func url(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).wav")
    }

    func noteURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).json")
    }

    func note(for id: UUID) -> Note? {
        guard let data = try? Data(contentsOf: noteURL(for: id)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Note.self, from: data)
    }

    func contains(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: url(for: id).path(percentEncoded: false))
    }

    /// Writes the clip, then drops the oldest beyond `limit`.
    func save(_ samples: [Float], sampleRate: Int, id: UUID, note: Note? = nil, limit: Int = ClipStore.limit) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.wav(samples, sampleRate: sampleRate).write(to: url(for: id), options: .atomic)
        if let note {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(note).write(to: noteURL(for: id), options: .atomic)
        }
        prune(keeping: limit)
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: url(for: id))
        try? FileManager.default.removeItem(at: noteURL(for: id))
    }

    func clear() {
        for file in files() { remove(file.url) }
    }

    /// A clip and its note.
    private func remove(_ wav: URL) {
        try? FileManager.default.removeItem(at: wav)
        try? FileManager.default.removeItem(at: wav.deletingPathExtension().appendingPathExtension("json"))
    }

    /// How many clips there are and their total size, for Settings.
    func usage() -> (count: Int, bytes: Int) {
        let all = files()
        return (all.count, all.reduce(0) { $0 + $1.bytes })
    }

    /// Keeps the `limit` newest clips.
    func prune(keeping limit: Int) {
        for file in files().sorted(by: { $0.date > $1.date }).dropFirst(max(0, limit)) {
            remove(file.url)
        }
    }

    private func files() -> [(url: URL, date: Date, bytes: Int)] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.filter { $0.pathExtension == "wav" }.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }
    }

    /// 16-bit PCM WAV: a 44-byte RIFF header and the samples, clipped to [-1, 1].
    static func wav(_ samples: [Float], sampleRate: Int) -> Data {
        let dataBytes = samples.count * 2
        var data = Data(capacity: 44 + dataBytes)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16))
        append(UInt16(1))  // PCM
        append(UInt16(1))  // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))  // bytes per second
        append(UInt16(2))  // block align
        append(UInt16(16))  // bits per sample
        data.append(contentsOf: Array("data".utf8)); append(UInt32(dataBytes))
        for sample in samples { append(Int16((max(-1, min(1, sample.isFinite ? sample : 0)) * Float(Int16.max)).rounded())) }
        return data
    }
}
