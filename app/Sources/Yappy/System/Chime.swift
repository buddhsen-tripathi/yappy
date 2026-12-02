import AppKit

/// Soft system sounds when listening starts and stops.
@MainActor
enum Chime {
    private static let start = NSSound(named: "Tink")
    private static let stop = NSSound(named: "Pop")

    static func playStart() { play(start) }
    static func playStop() { play(stop) }

    private static func play(_ sound: NSSound?) {
        guard let sound else { return }
        sound.stop()
        sound.volume = 0.35
        sound.play()
    }
}
