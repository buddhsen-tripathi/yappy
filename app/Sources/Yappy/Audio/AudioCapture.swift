@preconcurrency import AVFoundation
import AudioToolbox

/// What capture needs from an audio engine. `AVAudioEngine` in the app; a fake in tests, which can
/// switch devices and formats mid-recording without a microphone.
@MainActor
protocol InputEngine: AnyObject {
    /// A fresh engine for a new run. An engine caches the input's format when it's created, and the
    /// device's rate can change behind it (another app switching the microphone to 48 kHz): a stale
    /// format makes the next start fail ("formats don't match", -10868).
    func renew()
    /// Points the input at a device (nil: the system default).
    func select(device: AudioDeviceID?)
    /// The input's current format (sample rate 0 when there is no input).
    var inputFormat: AVAudioFormat { get }
    /// Delivers input buffers in whatever format the input produces right now.
    func installTap(bufferSize: AVAudioFrameCount, block: @escaping AVAudioNodeTapBlock)
    func removeTap()
    func start() throws
    func stop()
    /// Whether the engine is still running. A real device or format change stops it.
    var isRunning: Bool { get }
    /// Called when the device or its format changes (the engine has stopped itself by then).
    var onConfigurationChange: (@MainActor () -> Void)? { get set }
}

final class AVInputEngine: InputEngine {
    private var engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    var onConfigurationChange: (@MainActor () -> Void)?

    init() {
        observe()
    }

    func renew() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine = AVAudioEngine()
        observe()
    }

    private func observe() {
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onConfigurationChange?() }
        }
    }

    func select(device: AudioDeviceID?) {
        guard let unit = engine.inputNode.audioUnit, var id = device ?? AudioDevices.defaultInputID() else { return }
        // Setting the device, even the same one, makes the engine post a configuration change, which
        // would restart capture, which would set it again: only touch it when it really differs.
        var current = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        if AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                &current, &size) == noErr, current == id {
            Log.audio.debug("input device \(id) already selected")
        } else {
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            Log.audio.info("input device \(current) -> \(id), status \(status)")
        }
        matchHardwareRate()
    }

    /// The input node's engine side doesn't follow the hardware: a new engine (or one just pointed at
    /// another device) can sit at 44.1 kHz while the microphone runs at 48 kHz, and the engine then
    /// refuses to start ("formats don't match", -10868). Set the engine side to the hardware's rate.
    private func matchHardwareRate() {
        let node = engine.inputNode
        let hw = node.inputFormat(forBus: 0), client = node.outputFormat(forBus: 0)
        guard hw.sampleRate > 0, hw.sampleRate != client.sampleRate, let unit = node.audioUnit else { return }
        var asbd = client.streamDescription.pointee
        asbd.mSampleRate = hw.sampleRate
        let status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &asbd,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        Log.audio.info("engine side \(client.sampleRate) Hz -> hardware \(hw.sampleRate) Hz, status \(status)")
    }

    var isRunning: Bool { engine.isRunning }

    /// The hardware's format right now (the input side of the input node).
    var inputFormat: AVAudioFormat { engine.inputNode.inputFormat(forBus: 0) }

    func installTap(bufferSize: AVAudioFrameCount, block: @escaping AVAudioNodeTapBlock) {
        // No format: the tap takes the bus's own format, so a device that changed sample rate since the
        // last read can't trip AVFoundation's format check (an Objective-C exception Swift can't catch).
        engine.inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil, block: block)
    }

    func removeTap() { engine.inputNode.removeTap(onBus: 0) }

    func start() throws {
        engine.prepare()
        do {
            try engine.start()
        } catch {
            Log.audio.error("engine start failed: \(error.localizedDescription, privacy: .public) (\((error as NSError).code))")
            throw error
        }
    }

    func stop() { engine.stop() }
}

/// Microphone capture for push-to-talk: input converted to 16 kHz mono Float32 into an in-memory ring
/// buffer (no disk I/O), plus a level stream (RMS per 10 ms) for the waveform.
///
/// The microphone can change mid-dictation: AirPods connect or drop, a call app switches the input to
/// voice processing, the sample rate changes. The engine then stops itself; capture re-points the input
/// (falling back to the system default if the chosen device is gone), reinstalls the tap and carries on
/// into the same buffer, so the dictation continues across the switch.
@MainActor
final class AudioCapture {
    /// Longest utterance kept: older audio is overwritten.
    static let maxSeconds = 600  // a forgotten hands-free dictation: the newest 10 minutes are kept
    nonisolated static let capacity = AudioSpec.sampleRate * 600

    /// RMS of each 10 ms of captured audio, linear in [0, 1].
    let levels: AsyncStream<Float>

    private let engine: any InputEngine
    private let ring = SampleRing(capacity: AudioSpec.sampleRate * maxSeconds)
    private let levelSink: AsyncStream<Float>.Continuation
    private(set) var isRunning = false
    /// Core Audio UID of the input to use; nil (or a device that's gone) follows the system default.
    var preferredDeviceUID: String?

    /// Restarts after a device or format change during this dictation.
    private(set) var restarts = 0
    /// When recent restarts happened: more than `maxRestartsPerSecond` in a second is a loop, not a user
    /// plugging something in, and ends the dictation cleanly.
    private var recentRestarts: [ContinuousClock.Instant] = []
    nonisolated static let maxRestartsPerSecond = 3
    /// The device changed and capture couldn't restart: the dictation ends with what was heard so far.
    var onInterrupted: (@MainActor (String) -> Void)?

    init(engine: any InputEngine = AVInputEngine()) {
        self.engine = engine
        (levels, levelSink) = AsyncStream.makeStream(of: Float.self, bufferingPolicy: .bufferingNewest(128))
        engine.onConfigurationChange = { [weak self] in self?.configurationChanged() }
    }

    func start() throws {
        guard !isRunning else { return }
        _ = ring.drain()
        restarts = 0
        recentRestarts = []
        try run()
        isRunning = true
    }

    /// A fresh engine pointed at the device, tapped and started. The ring is left as it is.
    private func run() throws {
        engine.renew()
        engine.select(device: preferredDeviceUID.flatMap(AudioDevices.device(uid:))?.id)
        let format = engine.inputFormat
        Log.audio.info("start: \(format.sampleRate) Hz, \(format.channelCount) ch, preferred \(self.preferredDeviceUID ?? "default", privacy: .public)")
        guard format.sampleRate > 0, format.channelCount > 0 else {
            Log.audio.error("no input: format \(format.sampleRate) Hz, \(format.channelCount) ch")
            throw CaptureError.noInput
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioSpec.sampleRate),
                                         channels: 1, interleaved: false) else { throw CaptureError.format }
        engine.installTap(bufferSize: 1024, block: Self.tap(target: target, ring: ring, levels: levelSink))
        do {
            try engine.start()
        } catch {
            engine.removeTap()
            throw CaptureError.engine(error)
        }
    }

    /// The input changed under a running dictation: re-point, re-tap, restart, keep the audio so far.
    func configurationChanged() {
        Log.audio.info("configuration change: capturing \(self.isRunning), engine running \(self.engine.isRunning), restarts \(self.restarts)")
        guard isRunning else { return }  // idle: the next start reads the new device and format anyway
        guard !engine.isRunning else { return }  // a notice that didn't stop the engine needs nothing
        let now = ContinuousClock.now
        recentRestarts = recentRestarts.filter { now - $0 < .seconds(1) } + [now]
        engine.removeTap()
        engine.stop()
        if recentRestarts.count > Self.maxRestartsPerSecond {
            return interrupt()  // restarting keeps triggering more changes: stop with what was heard
        }
        do {
            try run()
            restarts += 1
        } catch {
            interrupt()
        }
    }

    private func interrupt() {
        Log.audio.error("capture interrupted after \(self.restarts) restarts")
        isRunning = false
        onInterrupted?("Microphone changed: kept what you said so far")
    }

    /// Everything captured so far, without stopping (for decoding finished phrases while recording).
    /// Nil once the ring has wrapped: positions in it would no longer match the utterance.
    func snapshot() -> [Float]? {
        guard isRunning else { return nil }
        let samples = ring.snapshot()
        return samples.count < ring.capacity ? samples : nil
    }

    /// What was captured since the last call, for a microphone that stays on.
    func take() -> [Float] { isRunning ? ring.take() : [] }

    /// Where to cut the audio after `from` so a finished phrase can be decoded now: the middle of the
    /// last pause that is at least `minPause` long, lies `minPhrase` or more after `from`, and has ended
    /// at least `guardTail` before the end (the speaker may be mid-pause). Quiet is relative to the
    /// speaker's own level, as for the release tail. Nil if there is no such pause yet.
    /// Defaults measured on 19 real recordings: phrases of 6 s+ cut at pauses of 0.45 s+ left 3.0% of words
    /// different from decoding each recording whole (2.5 s / 0.3 s: 5.4%), for a 70 ms mean wait after release.
    nonisolated static func phraseCut(_ samples: [Float], from: Int, sampleRate: Int, minPhrase: Double = 6.0,
                                      minPause: Double = 0.45, guardTail: Double = 0.2) -> Int? {
        let frame = sampleRate / 50  // 20 ms
        let rms = frameLevels(samples, sampleRate: sampleRate)
        let first = from / frame + Int(minPhrase * 50)
        let last = rms.count - Int(guardTail * 50)
        guard last > first, let quiet = quietLevel(rms) else { return nil }  // too early, or nothing said yet
        let need = Int(minPause * 50)
        var best: Int?, run = 0
        for f in from / frame..<last {
            run = rms[f] < quiet ? run + 1 : 0
            if run >= need, f - run / 2 >= first { best = (f - run / 2) * frame + frame / 2 }
        }
        return best
    }

    /// Whether the speaker had already gone quiet when the key came up (no tail worth waiting for).
    func endedInSilence() -> Bool {
        guard isRunning else { return true }
        return Self.endsInSilence(ring.snapshot(), sampleRate: AudioSpec.sampleRate)
    }

    /// True when the last `tail` seconds are well below the utterance's speech level: the last word is
    /// already in, so the release-tail wait would only add latency. Relative to the speaker's own level,
    /// so a noisy room or a quiet microphone doesn't change the answer.
    nonisolated static func endsInSilence(_ samples: [Float], sampleRate: Int, tail: Double = 0.2) -> Bool {
        let rms = frameLevels(samples, sampleRate: sampleRate)
        let tailFrames = Int(tail * 50)
        guard rms.count > tailFrames else { return false }  // too short to judge: wait for the tail
        guard let quiet = quietLevel(rms) else {
            // No contrast between quiet and loud: either nothing was said (skip the wait) or it was all
            // speech with no pause yet (the last word may still be going: wait).
            return (rms.max() ?? 0) < 0.003
        }
        return (rms.suffix(tailFrames).max() ?? 0) < quiet
    }

    /// RMS of each 20 ms frame.
    nonisolated static func frameLevels(_ samples: [Float], sampleRate: Int) -> [Float] {
        let frame = sampleRate / 50
        let frames = samples.count / frame
        var rms = [Float](repeating: 0, count: frames)
        samples.withUnsafeBufferPointer { p in
            for f in 0..<frames {
                var e: Float = 0
                for s in p[(f * frame)..<((f + 1) * frame)] { e += s * s }
                rms[f] = (e / Float(frame)).squareRoot()
            }
        }
        return rms
    }

    /// The level below which a frame counts as a pause: a quarter of the way from the room's noise floor
    /// (quietest 10% of frames) to the speaker's level (loudest 10%). Relative to both, so a fan or air
    /// conditioning, a quiet microphone or a loud voice don't change the answer. Nil if nothing was said.
    nonisolated static func quietLevel(_ rms: [Float]) -> Float? {
        guard !rms.isEmpty else { return nil }
        let sorted = rms.sorted()
        let noise = sorted[sorted.count / 10], speech = sorted[sorted.count * 9 / 10]
        guard speech > 0.003, speech > noise * 1.8 else { return nil }  // silence, or no speech above the noise
        return max(0.002, noise + (speech - noise) * 0.25)
    }

    /// Stops the microphone and returns everything captured since `start`.
    @discardableResult
    func stop() -> [Float] {
        guard isRunning else { return ring.drain() }  // an interrupted dictation still returns its audio
        engine.removeTap()
        engine.stop()
        isRunning = false
        let audio = ring.drain()
        let peak = audio.reduce(Float(0)) { max($0, abs($1)) }
        Log.audio.info("stop: \(audio.count) samples (\(Double(audio.count) / 16_000, format: .fixed(precision: 2)) s), peak \(peak), restarts \(self.restarts)")
        return audio
    }


    /// Built outside the main actor: the audio thread calls it. Converts each buffer to 16 kHz mono from
    /// whatever format it arrives in; the converter is built from the first buffer and rebuilt if the
    /// format ever changes, so no format is assumed up front.
    private nonisolated static func tap(target: AVAudioFormat, ring: SampleRing,
                                        levels: AsyncStream<Float>.Continuation) -> AVAudioNodeTapBlock {
        let converter = ConverterBox()
        var first = true
        return { buffer, _ in
            if first {
                first = false
                Log.audio.info("first buffer: \(buffer.format.sampleRate) Hz, \(buffer.format.channelCount) ch, \(buffer.frameLength) frames")
            }
            guard let out = converter.convert(buffer, to: target), let channel = out.floatChannelData?[0],
                  out.frameLength > 0 else { return }
            let samples = UnsafeBufferPointer(start: channel, count: Int(out.frameLength))
            ring.append(samples)
            let chunk = AudioSpec.sampleRate / 100
            var i = 0
            while i < samples.count {
                let slice = samples[i..<min(i + chunk, samples.count)]
                let meanSquare = slice.reduce(Float(0)) { $0 + $1 * $1 } / Float(slice.count)
                levels.yield(meanSquare.squareRoot())
                i += chunk
            }
        }
    }
}

enum CaptureError: LocalizedError {
    case noInput, format
    case engine(Error)

    var errorDescription: String? {
        switch self {
        case .noInput: "No microphone input is available"
        case .format: "The microphone format can't be converted to 16 kHz"
        case .engine(let error): "The microphone didn't start: \(error.localizedDescription)"
        }
    }
}

/// The tap's converter, owned by the audio thread (one tap calls it at a time).
final class ConverterBox: @unchecked Sendable {
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer, to target: AVAudioFormat) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.downmix = true  // multi-channel interfaces: mix, don't drop channels
            if converter == nil { Log.audio.error("no converter from \(buffer.format.description, privacy: .public)") }
        }
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if let error { Log.audio.error("convert failed: \(error.localizedDescription, privacy: .public)") }
        return error == nil ? out : nil
    }
}
