@preconcurrency import AVFoundation
import AudioToolbox

/// Microphone capture for push-to-talk: `AVAudioEngine` converted to 16 kHz mono Float32 into an
/// in-memory ring buffer (no disk I/O), plus a level stream (RMS per 10 ms) for the waveform.
@MainActor
final class AudioCapture {
    /// Longest utterance kept: older audio is overwritten.
    static let maxSeconds = 120

    /// RMS of each 10 ms of captured audio, linear in [0, 1].
    let levels: AsyncStream<Float>

    private let engine = AVAudioEngine()
    private let ring = SampleRing(capacity: AudioSpec.sampleRate * maxSeconds)
    private let levelSink: AsyncStream<Float>.Continuation
    private(set) var isRunning = false
    /// Core Audio UID of the input to use; nil (or a device that's gone) follows the system default.
    var preferredDeviceUID: String?

    init() {
        (levels, levelSink) = AsyncStream.makeStream(of: Float.self, bufferingPolicy: .bufferingNewest(128))
    }

    static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func requestPermission() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

    func start() throws {
        guard !isRunning else { return }
        _ = ring.drain()
        let input = engine.inputNode
        selectDevice(on: input)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInput }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioSpec.sampleRate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else { throw CaptureError.format }
        converter.downmix = true  // multi-channel interfaces: mix, don't drop channels
        input.installTap(onBus: 0, bufferSize: 1024, format: format,
                         block: Self.tap(converter: converter, target: target, ring: ring, levels: levelSink))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw CaptureError.engine(error)
        }
        isRunning = true
    }

    /// Stops the microphone and returns everything captured since `start`.
    @discardableResult
    func stop() -> [Float] {
        guard isRunning else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        return ring.drain()
    }

    /// Points the engine's input at the preferred device, or back at the system default.
    private func selectDevice(on input: AVAudioInputNode) {
        guard let unit = input.audioUnit else { return }
        guard var id = preferredDeviceUID.flatMap(AudioDevices.device(uid:))?.id ?? AudioDevices.defaultInputID() else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                             &id, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    /// Built outside the main actor: the audio thread calls it.
    private nonisolated static func tap(converter: AVAudioConverter, target: AVAudioFormat, ring: SampleRing,
                                        levels: AsyncStream<Float>.Continuation) -> AVAudioNodeTapBlock {
        let ratio = target.sampleRate / converter.inputFormat.sampleRate
        return { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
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
            guard error == nil, let channel = out.floatChannelData?[0], out.frameLength > 0 else { return }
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
