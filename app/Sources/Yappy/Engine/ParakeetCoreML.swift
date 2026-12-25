import CoreML
import Foundation

/// Parakeet TDT 0.6B v3 on CoreML: the encoder on the Neural Engine, TDT greedy decoding on the CPU,
/// with English-only decoding and command-phrase boosting (port of `ParakeetCoreML` in `src/yappy/asr.py`).
actor ParakeetCoreML {
    static let window = 240_000  // the preprocessor takes fixed 15 s windows
    static let frameS = 0.08  // one encoder frame = 8 x 10 ms
    static let blank = 8192
    static let durations = [0, 1, 2, 3, 4]
    static let maxSymbolsPerFrame = 10

    private let preprocessor: MLModel
    private let encoder: MLModel
    private let decoder: MLModel
    private let joint: MLModel
    private var booster: PhraseBooster?
    private let vocabulary: [String]
    /// Where the last `transcribe` spent its time.
    private(set) var lastTimings = Timings()

    struct Timings: Sendable {
        var preprocess: Duration = .zero, encode: Duration = .zero, decode: Duration = .zero
        var decoderCalls = 0, jointCalls = 0
    }

    // Reused inputs.
    private let audioInput: MLMultiArray
    private let encoderStep: MLMultiArray
    private let one: MLMultiArray

    /// Loads all four models (seconds; the first run of a new encoder also compiles it for the Neural Engine).
    init(bundle: ModelBundle, englishOnly: Bool = true, allowed: Set<Unicode.Scalar> = []) throws {
        func load(_ model: String, _ units: MLComputeUnits) throws -> MLModel {
            let config = MLModelConfiguration()
            config.computeUnits = units
            return try MLModel(contentsOf: bundle.model(model), configuration: config)
        }
        preprocessor = try load("Preprocessor", .cpuOnly)
        encoder = try load("Encoder_v2", .cpuAndNeuralEngine)
        // Per-step models are tiny: the CPU avoids per-call Neural Engine dispatch overhead.
        decoder = try load("Decoder", .cpuOnly)
        joint = try load("JointDecisionv3", .cpuOnly)

        vocabulary = bundle.vocabulary
        booster = PhraseBooster(keyterms: Keyterms.applying(bundle.profile), vocabulary: bundle.vocabulary,
                                englishOnly: englishOnly, allowed: allowed)
        audioInput = try .zeros([1, Self.window])
        encoderStep = try .zeros([1, 1024, 1])
        one = try .int32([1], shape: [1])
    }

    /// Swaps the boosted phrases (vocabulary, custom commands) without reloading the models.
    func configure(keyterms: [String: Double], englishOnly: Bool, allowed: Set<Unicode.Scalar> = [],
                   afterWake: [String: Double] = [:]) {
        booster = PhraseBooster(keyterms: keyterms, vocabulary: vocabulary, englishOnly: englishOnly, allowed: allowed,
                                afterWake: afterWake)
    }

    /// Runs one short silent clip so the first real dictation doesn't pay for warm-up.
    func warmUp() throws {
        _ = try transcribe([Float](repeating: 0, count: AudioSpec.sampleRate))
    }

    func transcribe(_ audio: [Float]) throws -> Transcript {
        lastTimings = Timings()
        return finish(try feed(audio, to: begin()))
    }

    // MARK: Phrase by phrase

    /// A transcription built up piece by piece, so finished phrases can be decoded while the user is
    /// still talking. The booster's state carries across pieces ("Yappy" only counts at the very start).
    struct Progress: Sendable {
        struct Piece: Sendable {
            let text: String
            let start: Double
            let end: Double
        }
        fileprivate(set) var pieces: [Piece] = []
        fileprivate(set) var boost: PhraseBooster.State?
        /// Audio consumed so far, in samples: the next piece starts here.
        fileprivate(set) var samples = 0
    }

    /// `isRequest`: it's known to be a request without the wake word, so installed apps' names are listened for.
    func begin(isRequest: Bool = false) -> Progress {
        Progress(boost: isRequest ? booster?.request : booster?.start)
    }

    /// Decodes the utterance from where `progress` stopped up to `end` (cut in a pause, so no word
    /// straddles two pieces). `audio` is everything heard so far. Each piece is decoded on its own: on real
    /// recordings, giving it the previous 2 s of audio or carrying the decoder's state over both dropped
    /// words at the boundaries (measured on 19 clips), so neither is done.
    func feed(_ audio: [Float], upTo end: Int? = nil, to progress: Progress) throws -> Progress {
        var p = progress
        let start = p.samples, end = min(end ?? audio.count, audio.count)
        guard end > start else { return p }
        for (offset, segment) in Self.splitWindows(Array(audio[start..<end])) where segment.count >= AudioSpec.sampleRate / 10 {
            let frames = try encode(segment)
            let base = Double(start + offset) / Double(AudioSpec.sampleRate)
            let t0 = ContinuousClock.now
            let decoded = try decode(frames.output, count: frames.count, boostState: &p.boost)
            lastTimings.decode += ContinuousClock.now - t0
            p.pieces += decoded.map { Progress.Piece(text: vocabulary[$0.0], start: base + $0.1, end: base + $0.2) }
        }
        p.samples = end
        return p
    }

    nonisolated func finish(_ progress: Progress) -> Transcript {
        let tokens = progress.pieces.map { (piece: $0.text, start: $0.start, end: $0.end) }
        let text = tokens.map(\.piece).joined().replacingOccurrences(of: "▁", with: " ")
        return Transcript(text: text.split(whereSeparator: \.isWhitespace).joined(separator: " "),
                          words: Self.mergeSubwords(tokens))
    }

    // MARK: Encoder

    private func encode(_ segment: ArraySlice<Float>) throws -> (output: MLMultiArray, count: Int) {
        audioInput.withUnsafeMutableBytes { raw, _ in
            let p = raw.bindMemory(to: Float32.self)
            p.initialize(repeating: 0)
            _ = p.update(fromContentsOf: segment)
        }
        let t0 = ContinuousClock.now
        let pre = try preprocessor.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "audio_signal": audioInput,
            "audio_length": try MLMultiArray.int32([Int32(segment.count)], shape: [1]),
        ]))
        let t1 = ContinuousClock.now
        let enc = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "mel": pre.featureValue(for: "mel")!,
            "mel_length": pre.featureValue(for: "mel_length")!,
        ]))
        lastTimings.preprocess += t1 - t0
        lastTimings.encode += ContinuousClock.now - t1
        guard let output = enc.featureValue(for: "encoder")?.multiArrayValue,
              let length = enc.featureValue(for: "encoder_length")?.multiArrayValue else {
            throw EngineError.badOutput("encoder")
        }
        return (output, min(length.int(at: [0]), output.shape[2].intValue))
    }

    // MARK: TDT greedy decoding (as FluidAudio's TdtDecoderV3), optionally boosted

    private func decode(_ frames: MLMultiArray, count: Int, boostState: inout PhraseBooster.State?)
        throws -> [(Int, Double, Double)] {
        var out: [(Int, Double, Double)] = []
        var (decoderOut, h, c) = try runDecoder(token: Self.blank, h: .zeros([2, 1, 640]), c: .zeros([2, 1, 640]))
        var t = 0, emittedHere = 0
        while t < count {
            frames.copyColumn(t, into: encoderStep)
            lastTimings.jointCalls += 1
            let j = try joint.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                "encoder_step": encoderStep, "decoder_step": decoderOut,
            ]))
            guard let tokenArray = j.featureValue(for: "token_id")?.multiArrayValue,
                  let durationArray = j.featureValue(for: "duration")?.multiArrayValue else {
                throw EngineError.badOutput("joint")
            }
            var token = tokenArray.int(at: [0, 0, 0])
            var nextBoost = boostState
            if let booster, let state = boostState,
               let ids = j.featureValue(for: "top_k_ids")?.multiArrayValue,
               let logits = j.featureValue(for: "top_k_logits")?.multiArrayValue {
                (token, nextBoost) = Self.rerank(ids.lastAxis(prefix: [0, 0, 0]), logits.lastAxis(prefix: [0, 0, 0]),
                                                 fallback: token, booster: booster, state: state, vocabSize: vocabulary.count)
            }
            var duration = Self.durations[durationArray.int(at: [0, 0, 0])]
            if token != Self.blank {
                boostState = nextBoost
                out.append((token, Double(t) * Self.frameS, Double(t + max(duration, 1)) * Self.frameS))
                (decoderOut, h, c) = try runDecoder(token: token, h: h, c: c)
                emittedHere += 1
                if duration == 0, emittedHere >= Self.maxSymbolsPerFrame { duration = 1 }
            } else if duration == 0 {
                duration = 1
            }
            if duration > 0 { emittedHere = 0 }
            t += duration
        }
        return out
    }

    /// The best of the joint's top-k after adding each token's boost.
    private static func rerank(_ ids: [Double], _ logits: [Double], fallback: Int, booster: PhraseBooster,
                               state: PhraseBooster.State, vocabSize: Int) -> (Int, PhraseBooster.State) {
        var best = fallback, bestScore = -Double.infinity, bestState = state
        for (idValue, logit) in zip(ids, logits) {
            let id = Int(idValue)
            var score = logit, next = state
            if id != blank && id < vocabSize {
                let (s, delta) = booster.advance(state, token: id)
                (score, next) = (logit + delta, s)
            }
            if score > bestScore { (best, bestScore, bestState) = (id, score, next) }
        }
        return (best, bestState)
    }

    private func runDecoder(token: Int, h: MLMultiArray, c: MLMultiArray) throws
        -> (MLMultiArray, MLMultiArray, MLMultiArray) {
        lastTimings.decoderCalls += 1
        let out = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "targets": try MLMultiArray.int32([Int32(token)], shape: [1, 1]),
            "target_length": one, "h_in": h, "c_in": c,
        ]))
        guard let d = out.featureValue(for: "decoder")?.multiArrayValue,
              let h = out.featureValue(for: "h_out")?.multiArrayValue,
              let c = out.featureValue(for: "c_out")?.multiArrayValue else { throw EngineError.badOutput("decoder") }
        return (d, h, c)
    }

    // MARK: Helpers

    /// Long audio cut into <= 15 s pieces at the quietest 10 ms in the last 5 s of each.
    static func splitWindows(_ audio: [Float], maxLength: Int = window) -> [(Int, ArraySlice<Float>)] {
        var out: [(Int, ArraySlice<Float>)] = [], start = 0
        let sr = AudioSpec.sampleRate, frame = sr / 100
        while audio.count - start > maxLength {
            let lo = start + maxLength - 5 * sr
            // Energy of each 10 ms frame (a moving sum, sampled every frame).
            var bestFrame = 0, bestEnergy = Double.infinity
            for f in 0..<((5 * sr - frame) / frame + 1) {
                var e = 0.0
                for s in audio[(lo + f * frame)..<(lo + f * frame + frame)] { e += Double(s) * Double(s) }
                if e < bestEnergy { (bestFrame, bestEnergy) = (f, e) }
            }
            let cut = lo + bestFrame * frame + frame / 2
            out.append((start, audio[start..<cut]))
            start = cut
        }
        out.append((start, audio[start...]))
        return out
    }

    /// SentencePiece pieces -> words. A piece starting with "▁" starts a new word.
    static func mergeSubwords(_ tokens: [(piece: String, start: Double, end: Double)]) -> [Word] {
        var words: [(text: String, start: Double, end: Double)] = []
        for (piece, start, end) in tokens {
            if words.isEmpty || piece.hasPrefix(" ") || piece.hasPrefix("▁") {
                let text = piece.replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespaces)
                words.append((text, start, end))
            } else {
                words[words.count - 1].text += piece
                words[words.count - 1].end = end
            }
        }
        return words.filter { !$0.text.isEmpty }.map { Word(text: $0.text, start: $0.start, end: $0.end) }
    }
}

enum EngineError: LocalizedError {
    case badOutput(String)

    var errorDescription: String? {
        switch self {
        case .badOutput(let model): "Unexpected output from the \(model) model"
        }
    }
}
