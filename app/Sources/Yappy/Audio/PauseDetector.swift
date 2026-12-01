import Foundation

/// Measures the silence before each word (port of `src/yappy/pauses.py`).
///
/// Parakeet returns gapless word timings: the silence is folded into the end of the previous
/// word, so pauses can't be read from timestamps. Instead the audio energy is checked around
/// each word boundary, against a threshold that adapts to how loud the recording is.
enum PauseDetector {
    static let frameS = 0.01
    /// Timestamps can be a few frames off, so search a little past the word start.
    static let slackS = 0.12

    /// Seconds of silence just before each word (0 for the first word).
    static func pausesBefore(_ words: [Word], audio: [Float]) -> [Double] {
        let silent = silenceMask(frameDB(audio))
        let duration = Double(audio.count) / Double(AudioSpec.sampleRate)
        var out = [0.0]
        for (prev, cur) in zip(words, words.dropFirst()) {
            let lo = Int(max(prev.start + 0.05, 0) / frameS)
            let hi = Int(min(cur.start + slackS, duration) / frameS)
            let a = min(max(lo, 0), silent.count), b = min(max(hi, 0), silent.count)
            out.append(b > a ? Double(longestRun(silent[a..<b])) * frameS : 0)
        }
        return out
    }

    /// Level of each 10 ms frame in dBFS.
    static func frameDB(_ audio: [Float]) -> [Double] {
        let n = Int(Double(AudioSpec.sampleRate) * frameS)
        let frames = audio.count / n
        return (0..<frames).map { f in
            var sum = 0.0
            for s in audio[(f * n)..<((f + 1) * n)] { sum += Double(s) * Double(s) }
            return 20 * log10((sum / Double(n) + 1e-12).squareRoot())
        }
    }

    /// Frames well below speech level.
    static func silenceMask(_ db: [Double]) -> [Bool] {
        guard !db.isEmpty else { return [] }
        let sorted = db.sorted()
        let speech = percentile(sorted, 90), floor = percentile(sorted, 10)
        let threshold = max(floor + 6, speech - 30)
        return db.map { $0 < threshold }
    }

    /// numpy's default (linear) percentile of an ascending array.
    static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        let pos = q / 100 * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down)), hi = min(lo + 1, sorted.count - 1)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - Double(lo))
    }

    private static func longestRun(_ mask: ArraySlice<Bool>) -> Int {
        var best = 0, current = 0
        for silent in mask {
            current = silent ? current + 1 : 0
            best = max(best, current)
        }
        return best
    }
}
