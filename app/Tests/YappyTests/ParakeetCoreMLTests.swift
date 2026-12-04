import Foundation
import Testing
@testable import Yappy

/// Loads the shipping bundle and transcribes real clips; checks text, word timings and routing against
/// the Python CoreML reference, then measures warm latency. Skipped unless the bundle is exported and the
/// clips are generated (both stay out of git). Benchmarks that only print run with YAPPY_BENCH=1.
@Suite("ParakeetCoreML end to end", .serialized,
       .enabled(if: Fixture.bundle != nil && Fixture.hasClips, "exports/yappy-0.1-beta-coreml or data/commands_synth missing"))
struct ParakeetCoreMLTests {
    struct Golden: Decodable {
        let decoding: DecodingProfile
        let clips: [Clip]
    }
    struct Clip: Decodable, CustomTestStringConvertible {
        let clip: String
        let text: String
        let words: [WordJSON]
        let route: ParsedJSON
        var testDescription: String { URL(filePath: clip).lastPathComponent }
    }

    static let golden: Golden? = try? Fixture.load("transcripts")
    /// One engine for the suite: loading compiles the encoder for the Neural Engine.
    static let engine: ParakeetCoreML? = Fixture.bundle.flatMap { bundle in
        do { return try ParakeetCoreML(bundle: bundle) } catch { print("[engine] load failed: \(error)"); return nil }
    }

    @Test func bundleMatchesFixtureProfile() throws {
        let bundle = try #require(Fixture.bundle)
        #expect(bundle.profile == Self.golden?.decoding)
        #expect(bundle.vocabulary.count == 8192)
    }

    @Test(arguments: golden?.clips ?? [])
    func transcribesLikeReference(_ clip: Clip) async throws {
        let engine = try #require(Self.engine)
        let audio = try Fixture.audio(clip.clip)
        let transcript = try await engine.transcribe(audio)
        #expect(transcript.text == clip.text)
        #expect(transcript.words.map(\.text) == clip.words.map(\.text))
        for (got, want) in zip(transcript.words, clip.words) {
            #expect(abs(got.start - want.start) < 1e-6 && abs(got.end - want.end) < 1e-6, "\(got) vs \(want)")
        }
        let routed = CommandRouter().route(transcript, audio: audio)
        #expect(routed.text == clip.route.text)
        #expect(routed.json == clip.route.actions)
    }

    @Test func warmLatency() async throws {
        let engine = try #require(Self.engine)
        let clip = try #require(Self.golden?.clips.first)
        let audio = try Fixture.audio(clip.clip)
        _ = try await engine.transcribe(audio)  // warm
        var best = Duration.seconds(1_000)
        for _ in 0..<3 {
            let start = ContinuousClock.now
            _ = try await engine.transcribe(audio)
            best = min(best, ContinuousClock.now - start)
        }
        let ms = best / .milliseconds(1)
        let seconds = Double(audio.count) / Double(AudioSpec.sampleRate)
        print("[latency] \(String(format: "%.1f", seconds)) s clip → \(String(format: "%.0f", ms)) ms warm (RTF \(String(format: "%.3f", ms / 1000 / seconds)))")
        #expect(ms < 1_500, "warm transcription took \(ms) ms")
    }

    /// Decoding phrase by phrase while the user talks, as the controller does (the audio arriving
    /// 300 ms at a time, cuts in pauses): each phrase decodes as it would on its own, so the result
    /// matches the per-clip reference transcripts, on the utterance's own clock.
    @Test func streamedPhrasesMatchTheReference() async throws {
        let engine = try #require(Self.engine)
        let clips = try #require(Self.golden?.clips)
        let pause = [Float](repeating: 0, count: AudioSpec.sampleRate * 6 / 10)
        var audio: [Float] = [], bounds: [Int] = []
        for clip in clips {
            audio += try Fixture.audio(clip.clip)
            bounds.append(audio.count)
            audio += pause
        }
        var progress = await engine.begin(), cuts: [Int] = []
        let step = AudioSpec.sampleRate * 3 / 10
        for heard in stride(from: step, through: audio.count, by: step) {
            if let cut = AudioCapture.phraseCut(Array(audio[..<heard]), from: progress.samples,
                                                sampleRate: AudioSpec.sampleRate) {
                progress = try await engine.feed(audio, upTo: cut, to: progress)
                cuts.append(cut)
            }
        }
        progress = try await engine.feed(audio, to: progress)
        let streamed = engine.finish(progress)
        let reference = clips.map(\.text).joined(separator: " ")
        print("[stream] cuts at \(cuts.map { String(format: "%.2f", Double($0) / 16_000) }) s; clips end at "
              + "\(bounds.map { String(format: "%.2f", Double($0) / 16_000) }) s\n  reference: \(reference)\n  streamed:  \(streamed.text)")
        // Every cut falls at a pause between clips (a clip's own trailing silence counts), never mid-clip.
        #expect(cuts.allSatisfy { cut in bounds.contains { abs(cut - $0) <= pause.count } })
        #expect(streamed.text == reference)
        #expect(zip(streamed.words, streamed.words.dropFirst()).allSatisfy { $0.start <= $1.start })
        #expect((streamed.words.last?.end ?? 0) <= Double(audio.count) / 16_000)
    }

    /// The wait after the key comes up, streaming vs decoding everything at release (prints only).
    @Test(.enabled(if: Fixture.benchmarks)) func releaseLatencyWithStreaming() async throws {
        let engine = try #require(Self.engine)
        let clips = try #require(Self.golden?.clips)
        let pause = [Float](repeating: 0, count: AudioSpec.sampleRate * 5 / 10)
        var phrase: [Float] = []
        for clip in clips { phrase += try Fixture.audio(clip.clip) + pause }
        for repeats in [1, 2] {
            let audio = Array((0..<repeats).map { _ in phrase }.joined())
            _ = try await engine.transcribe(audio)  // warm
            var start = ContinuousClock.now
            _ = try await engine.transcribe(audio)
            let whole = ContinuousClock.now - start
            var progress = await engine.begin()
            let step = AudioSpec.sampleRate * 3 / 10
            for heard in stride(from: step, through: audio.count, by: step) {
                if let cut = AudioCapture.phraseCut(Array(audio[..<heard]), from: progress.samples,
                                                    sampleRate: AudioSpec.sampleRate) {
                    progress = try await engine.feed(audio, upTo: cut, to: progress)
                }
            }
            start = ContinuousClock.now
            _ = engine.finish(try await engine.feed(audio, to: progress))
            let streamed = ContinuousClock.now - start
            print(String(format: "[release] %.1f s dictation: whole at release %.0f ms, streamed %.0f ms (last %.1f s left)",
                         Double(audio.count) / 16_000, whole / .milliseconds(1), streamed / .milliseconds(1),
                         Double(audio.count - progress.samples) / 16_000))
        }
    }

    /// Replays real recordings (YAPPY_CLIPS=<dir of 16 kHz WAVs>) as the controller would: audio arriving
    /// every 300 ms, phrases cut and decoded while "recording", then what's left after release.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_CLIPS"] != nil))
    func realClipsStreaming() async throws {
        let engine = try #require(Self.engine)
        let dir = URL(filePath: ProcessInfo.processInfo.environment["YAPPY_CLIPS"]!)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }
        _ = try await engine.transcribe([Float](repeating: 0, count: 16_000))
        for file in files {
            let audio = try Fixture.audio(file.path)
            guard audio.count > 16_000 * 4 else { continue }
            var progress = await engine.begin(), cuts = 0
            let step = 16_000 * 3 / 10
            for heard in stride(from: step, through: audio.count, by: step) {
                if let cut = AudioCapture.phraseCut(Array(audio[..<heard]), from: progress.samples, sampleRate: 16_000) {
                    progress = try await engine.feed(audio, upTo: cut, to: progress)
                    cuts += 1
                }
            }
            let start = ContinuousClock.now
            let streamed = engine.finish(try await engine.feed(audio, to: progress))
            let after = ContinuousClock.now - start
            let whole = try await engine.transcribe(audio)
            // Words only: punctuation and capitals aside.
            func words(_ t: String) -> [String] {
                t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
            }
            let a = words(whole.text), b = words(streamed.text)
            let differ = Self.editDistance(a, b)
            // Speech level vs the quietest stretches, as phraseCut judges them.
            let frame = 320
            let rms = stride(from: 0, to: audio.count - frame, by: frame).map { i in
                (audio[i..<(i + frame)].reduce(Float(0)) { $0 + $1 * $1 } / Float(frame)).squareRoot()
            }.sorted()
            let p10 = rms[rms.count / 10], p90 = rms[rms.count * 9 / 10]
            print(String(format: "[real] %5.1f s: %2d cuts, left %4.1f s, after release %4.0f ms, %d/%d words differ from whole | noise/speech %.2f",
                         Double(audio.count) / 16_000, cuts, Double(audio.count - progress.samples) / 16_000,
                         after / .milliseconds(1), differ, a.count, p10 / max(p90, 1e-9)))
            if differ > 0 { print("    whole:    \(whole.text)\n    streamed: \(streamed.text)") }
        }
    }

    /// Cut settings vs accuracy and speed on real recordings (YAPPY_CLIPS): total words that differ from
    /// transcribing each clip whole, and the mean / worst wait after release.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["YAPPY_CLIPS"] != nil))
    func cutSettingsSweep() async throws {
        let engine = try #require(Self.engine)
        let dir = URL(filePath: ProcessInfo.processInfo.environment["YAPPY_CLIPS"]!)
        let clips = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.map { try Fixture.audio($0.path) }.filter { $0.count > 16_000 * 4 }
        func words(_ t: String) -> [String] {
            t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
        }
        var wholes: [[String]] = []
        for audio in clips { wholes.append(words(try await engine.transcribe(audio).text)) }
        let total = wholes.reduce(0) { $0 + $1.count }
        for (phrase, pause) in [(2.5, 0.3), (4.0, 0.3), (4.0, 0.45), (6.0, 0.45), (8.0, 0.5)] {
            var differ = 0, waits: [Double] = []
            for (audio, whole) in zip(clips, wholes) {
                var progress = await engine.begin()
                let step = 16_000 * 3 / 10
                for heard in stride(from: step, through: audio.count, by: step) {
                    if let cut = AudioCapture.phraseCut(Array(audio[..<heard]), from: progress.samples, sampleRate: 16_000,
                                                        minPhrase: phrase, minPause: pause) {
                        progress = try await engine.feed(audio, upTo: cut, to: progress)
                    }
                }
                let t0 = ContinuousClock.now
                let streamed = engine.finish(try await engine.feed(audio, to: progress))
                waits.append((ContinuousClock.now - t0) / .milliseconds(1))
                differ += Self.editDistance(whole, words(streamed.text))
            }
            print(String(format: "[sweep] phrase >= %.1f s, pause >= %.2f s: %3d / %d words differ (%.1f%%), wait mean %3.0f ms, worst %3.0f ms",
                         phrase, pause, differ, total, 100 * Double(differ) / Double(total), waits.reduce(0, +) / Double(waits.count),
                         waits.max() ?? 0))
        }
    }

    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var prev = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let tmp = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = tmp
            }
        }
        return a.isEmpty ? b.count : row[b.count]
    }

    /// Where the time goes, by clip length (prints only).
    @Test(.enabled(if: Fixture.benchmarks)) func latencyProfile() async throws {
        let engine = try #require(Self.engine)
        let clip = try #require(Self.golden?.clips.first)
        let speech = try Fixture.audio(clip.clip)
        for seconds in [1.0, 3.0, 5.0, 10.0, 15.0, 30.0] {
            let n = Int(seconds * Double(AudioSpec.sampleRate))
            let audio = (0..<n).map { speech[$0 % speech.count] }
            _ = try await engine.transcribe(audio)
            var best = Duration.seconds(1_000), timings = await engine.lastTimings
            for _ in 0..<3 {
                let start = ContinuousClock.now
                _ = try await engine.transcribe(audio)
                let took = ContinuousClock.now - start
                if took < best { (best, timings) = (took, await engine.lastTimings) }
            }
            func ms(_ d: Duration) -> String { String(format: "%6.1f", d / .milliseconds(1)) }
            print("[profile] \(String(format: "%4.0f", seconds)) s: total \(ms(best)) ms = preprocess \(ms(timings.preprocess))"
                  + " + encoder \(ms(timings.encode)) + decode \(ms(timings.decode))"
                  + " (\(timings.jointCalls) joint, \(timings.decoderCalls) decoder calls)")
        }
    }
}
