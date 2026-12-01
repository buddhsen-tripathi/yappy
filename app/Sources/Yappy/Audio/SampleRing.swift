import Synchronization

/// Fixed-capacity in-memory ring of audio samples, safe to write from the audio thread.
/// When full it keeps the newest `capacity` samples. Nothing touches the disk.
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
        storage = Mutex(Storage(buffer: [Float](repeating: 0, count: capacity)))
    }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        storage.withLock { s in
            for sample in samples.suffix(capacity) {
                s.buffer[s.write] = sample
                s.write = (s.write + 1) % capacity
            }
            s.count = min(capacity, s.count + samples.count)
        }
    }

    /// All buffered samples, oldest first, and empties the ring.
    func drain() -> [Float] {
        storage.withLock { s in
            let start = (s.write - s.count + capacity) % capacity
            let out = start + s.count <= capacity
                ? Array(s.buffer[start..<(start + s.count)])
                : Array(s.buffer[start...] + s.buffer[..<(s.write)])
            s.count = 0
            s.write = 0
            return out
        }
    }

    var count: Int { storage.withLock { $0.count } }
}
