import Synchronization

/// In-memory ring of audio samples, safe to write from the audio thread. Storage grows with the
/// dictation (memory is what was said, not the cap) up to `capacity`; when full it keeps the newest
/// `capacity` samples. Nothing touches the disk.
final class SampleRing: Sendable {
    private struct Storage {
        var buffer: [Float]
        var write = 0  // next index to write
        var count = 0
    }

    let capacity: Int
    private let storage: Mutex<Storage>

    init(capacity: Int) {
        self.capacity = capacity
        storage = Mutex(Storage(buffer: []))
    }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        storage.withLock { s in
            if s.buffer.count < capacity, s.count + samples.count > s.buffer.count {
                // Not wrapped yet (write == count): grow in ~30 s steps, so appends stay cheap.
                let size = min(capacity, max(s.count + samples.count, s.buffer.count + 16_000 * 30))
                s.buffer += [Float](repeating: 0, count: size - s.buffer.count)
                s.write = s.count  // a ring that was exactly full had wrapped `write` to 0
            }
            for sample in samples.suffix(capacity) {
                s.buffer[s.write] = sample
                s.write = (s.write + 1) % s.buffer.count
            }
            s.count = min(capacity, s.count + samples.count)
        }
    }

    /// All buffered samples, oldest first, without emptying the ring.
    func snapshot() -> [Float] { snapshot(clearing: false) }

    private func snapshot(clearing: Bool) -> [Float] {
        storage.withLock { s in
            let n = max(s.buffer.count, 1)
            let start = (s.write - s.count + n) % n
            defer { if clearing { (s.count, s.write) = (0, 0) } }
            return start + s.count <= n
                ? Array(s.buffer[start..<(start + s.count)])
                : Array(s.buffer[start...] + s.buffer[..<s.write])
        }
    }

    /// All buffered samples, oldest first, and empties the ring.
    func drain() -> [Float] {
        storage.withLock { s in
            let n = max(s.buffer.count, 1)
            let start = (s.write - s.count + n) % n
            let out = start + s.count <= n
                ? Array(s.buffer[start..<(start + s.count)])
                : Array(s.buffer[start...] + s.buffer[..<(s.write)])
            s.count = 0
            s.write = 0
            s.buffer = []  // a long dictation's memory goes back right away
            return out
        }
    }

    /// All buffered samples, oldest first, emptied but with the storage kept: for reading a microphone
    /// that stays on many times a second.
    func take() -> [Float] { snapshot(clearing: true) }

    var count: Int { storage.withLock { $0.count } }
}
