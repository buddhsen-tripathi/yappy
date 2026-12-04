import AVFoundation
import Testing
@testable import Yappy

/// An input that can change device and format mid-recording, like AirPods connecting (48 kHz stereo to
/// 16 kHz mono call mode) or a call app switching the microphone to voice processing.
@MainActor
final class FakeInputEngine: InputEngine {
    var format: AVAudioFormat
    var onConfigurationChange: (@MainActor () -> Void)?
    private(set) var tap: AVAudioNodeTapBlock?
    private(set) var selected: [AudioDeviceID?] = []
    private(set) var starts = 0
    var failNextStart = false
    /// Like AVAudioEngine: running after start, stopped by stop or by a real device change.
    private(set) var isRunning = false
    /// Like AVAudioEngine: selecting a device posts a configuration change (without stopping the engine).
    var selectPostsChange = false

    init(rate: Double = 48_000, channels: AVAudioChannelCount = 2) {
        format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
    }

    private(set) var renewals = 0
    func renew() {
        renewals += 1
        tap = nil
        isRunning = false
    }

    func select(device: AudioDeviceID?) {
        selected.append(device)
        if selectPostsChange { Task { @MainActor in self.onConfigurationChange?() } }
    }
    var inputFormat: AVAudioFormat { format }
    func installTap(bufferSize: AVAudioFrameCount, block: @escaping AVAudioNodeTapBlock) {
        precondition(tap == nil, "tap installed twice")  // AVAudioEngine throws on a second tap
        tap = block
    }
    func removeTap() { tap = nil }

    func start() throws {
        if failNextStart {
            failNextStart = false
            throw NSError(domain: "fake", code: 1)
        }
        starts += 1
        isRunning = true
    }

    func stop() { isRunning = false }

    /// `seconds` of a tone in the current format, through the tap in 1024-frame buffers.
    func speak(_ seconds: Double, amplitude: Float = 0.3) {
        guard let tap else { return }
        var left = Int(seconds * format.sampleRate)
        while left > 0 {
            let n = min(1024, left)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            for c in 0..<Int(format.channelCount) {
                for i in 0..<n { buffer.floatChannelData![c][i] = amplitude * sin(Float(i) * 0.05) }
            }
            tap(buffer, AVAudioTime(sampleTime: 0, atRate: format.sampleRate))
            left -= n
        }
    }

    /// The device changes under a running engine: new format, then the notification.
    func switchDevice(rate: Double, channels: AVAudioChannelCount) {
        format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
        isRunning = false  // a real change stops the engine
        onConfigurationChange?()
    }

    /// The engine tells us something changed but keeps running: nothing to do.
    func spuriousChange() { onConfigurationChange?() }
}

@MainActor
@Suite("Microphone changes mid-dictation")
struct AudioCaptureTests {
    let sr = Double(AudioSpec.sampleRate)

    @Test func dictationContinuesAcrossDeviceSwitches() throws {
        let fake = FakeInputEngine(rate: 48_000, channels: 2)  // built-in mic via an aggregate
        let capture = AudioCapture(engine: fake)
        try capture.start()
        fake.speak(1.0)
        fake.switchDevice(rate: 16_000, channels: 1)  // AirPods connect: call mode
        fake.speak(1.0)
        fake.switchDevice(rate: 44_100, channels: 1)  // AirPods drop: back to another mic
        fake.speak(0.5)
        #expect(capture.isRunning && capture.restarts == 2 && fake.starts == 3)
        let audio = capture.stop()
        #expect(abs(Double(audio.count) / sr - 2.5) < 0.05, "got \(Double(audio.count) / sr) s")
        #expect(audio.contains { abs($0) > 0.1 })  // real signal, not silence from a dead tap
        #expect(fake.tap == nil)
    }

    @Test func failedRestartKeepsWhatWasSaidAndReportsIt() throws {
        let fake = FakeInputEngine()
        let capture = AudioCapture(engine: fake)
        var reported: String?
        capture.onInterrupted = { reported = $0 }
        try capture.start()
        fake.speak(1.2)
        fake.failNextStart = true
        fake.switchDevice(rate: 24_000, channels: 1)
        #expect(!capture.isRunning)
        #expect(reported?.contains("Microphone changed") == true)
        let audio = capture.stop()  // the controller types this instead of dropping it
        #expect(abs(Double(audio.count) / sr - 1.2) < 0.05)
        #expect(fake.tap == nil)
    }

    @Test func changesWhileIdleAreLeftForTheNextStart() throws {
        let fake = FakeInputEngine()
        let capture = AudioCapture(engine: fake)
        fake.switchDevice(rate: 16_000, channels: 1)
        #expect(fake.starts == 0 && fake.tap == nil)
        try capture.start()
        fake.speak(0.5)
        #expect(abs(Double(capture.stop().count) / sr - 0.5) < 0.05)
    }

    @Test func aChosenMicThatIsGoneFallsBackToTheDefault() throws {
        let fake = FakeInputEngine()
        let capture = AudioCapture(engine: fake)
        capture.preferredDeviceUID = "unplugged-usb-mic"
        try capture.start()
        fake.switchDevice(rate: 16_000, channels: 1)
        #expect(fake.selected == [nil, nil])  // nil = system default, on start and on restart
        _ = capture.stop()
    }

    @Test func formatChangeWithoutANotificationStillConverts() throws {
        // Buffers arrive in a new format before (or without) the notification: the converter follows.
        let fake = FakeInputEngine(rate: 48_000, channels: 2)
        let capture = AudioCapture(engine: fake)
        try capture.start()
        fake.speak(0.5)
        fake.format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1)!
        fake.speak(0.5)
        #expect(abs(Double(capture.stop().count) / sr - 1.0) < 0.05)
    }

    @Test func selectingTheSameMicDoesNotStartARestartLoop() async throws {
        let fake = FakeInputEngine()
        fake.selectPostsChange = true  // as on macOS: setting the device posts a change notice
        let capture = AudioCapture(engine: fake)
        try capture.start()
        for _ in 0..<5 { await Task.yield() }  // let the posted notices arrive
        fake.speak(1.0)
        #expect(capture.isRunning && capture.restarts == 0 && fake.starts == 1)
        fake.spuriousChange()
        #expect(capture.restarts == 0)
        #expect(abs(Double(capture.stop().count) / sr - 1.0) < 0.05)
    }

    @Test func aChangeStormEndsTheDictationCleanly() throws {
        let fake = FakeInputEngine()
        let capture = AudioCapture(engine: fake)
        var reported: String?
        capture.onInterrupted = { reported = $0 }
        try capture.start()
        fake.speak(0.8)
        for _ in 0..<(AudioCapture.maxRestartsPerSecond + 2) { fake.switchDevice(rate: 16_000, channels: 1) }
        #expect(!capture.isRunning && reported != nil)
        #expect(capture.restarts == AudioCapture.maxRestartsPerSecond)
        #expect(abs(Double(capture.stop().count) / sr - 0.8) < 0.05)  // what was said is kept
    }

    @Test func everyStartUsesAFreshEngine() throws {
        // A long-lived engine keeps the rate it saw at launch; the mic can move to 48 kHz behind it.
        let fake = FakeInputEngine(rate: 44_100, channels: 1)
        let capture = AudioCapture(engine: fake)
        try capture.start()
        fake.speak(0.5)
        _ = capture.stop()
        fake.format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!  // another app changed it
        try capture.start()
        fake.speak(0.5)
        #expect(fake.renewals == 2)
        #expect(abs(Double(capture.stop().count) / sr - 0.5) < 0.05)
    }

    @Test func ringGrowingFromExactlyFullKeepsEverySample() {
        let ring = SampleRing(capacity: 16_000 * 600)
        let first = (0..<(16_000 * 30)).map { Float($0) }  // fills the first 30 s step exactly
        first.withUnsafeBufferPointer { ring.append($0) }
        let second: [Float] = [-1, -2, -3]
        second.withUnsafeBufferPointer { ring.append($0) }
        let all = ring.drain()
        #expect(all.count == first.count + 3)
        #expect(all.prefix(3) == [0, 1, 2] && all.suffix(3) == [-1, -2, -3])
    }
}
