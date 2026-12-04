import AVFoundation
import Foundation
import Testing
@testable import Yappy

/// Golden data written by `tools/swift_fixtures.py` from the Python reference implementation.
enum Fixture {
    static func load<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
                               "missing fixture \(name).json")
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    /// The repository root (…/app/Tests/YappyTests/Fixtures.swift → four levels up).
    static let repoRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The shipping model bundle, if it has been exported on this machine (it is not in git).
    static var bundle: ModelBundle? {
        try? ModelBundle(url: repoRoot.appending(path: "exports/yappy-0.1-beta-coreml"))
    }

    /// The synthetic clips the end-to-end fixtures were made from (`yappy-bench` writes them to `data/`).
    static var hasClips: Bool {
        FileManager.default.fileExists(atPath: repoRoot.appending(path: "data/commands_synth/native_us_00.wav").path)
    }

    /// Print-only benchmarks (latency profiles, streaming sweeps) run with YAPPY_BENCH=1.
    static let benchmarks = ProcessInfo.processInfo.environment["YAPPY_BENCH"] != nil

    /// A 16 kHz mono clip from `data/` as Float32 samples.
    static func audio(_ relativePath: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: relativePath.hasPrefix("/") ? URL(filePath: relativePath)
                                                                           : repoRoot.appending(path: relativePath))
        let format = file.processingFormat
        precondition(format.sampleRate == Double(AudioSpec.sampleRate) && format.channelCount == 1, "fixture clips are 16 kHz mono")
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}

/// `{"kind": "press_key", "arg": "enter"}` as the router's types.
struct ActionJSON: Decodable, Equatable, CustomStringConvertible {
    let kind: String
    let arg: String
    var description: String { arg.isEmpty ? kind : "\(kind)(\(arg))" }
}

struct ParsedJSON: Decodable {
    let text: String
    let actions: [ActionJSON]
}

extension ParsedUtterance {
    var json: [ActionJSON] { actions.map { ActionJSON(kind: $0.kind.rawValue, arg: $0.arg) } }
}

struct WordJSON: Decodable {
    let text: String
    let start: Double
    let end: Double
    var word: Word { Word(text: text, start: start, end: end) }
}
