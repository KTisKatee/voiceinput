import AppKit

/// Short start/stop/lock cues, played to the default output device (so they go
/// to AirPods without touching the mic input). The .m4a files are copied into
/// the bundle's Resources by make_app.sh and make_standalone.sh; if absent,
/// playback is a silent no-op.
enum Sounds {
    private static let startSound = load("start")
    private static let stopSound = load("stop")
    private static let lockSound = load("lock")

    static func start() { play(startSound) }
    /// End of push-to-talk. The start cue now plays tapMax after the press
    /// (StartCue), so on a short hold it may still be playing: cut it off
    /// (and the lock cue too, so two cues never overlap).
    static func stop() {
        cutOffStartAndLock()
        play(stopSound)
    }
    /// Double-tap confirmed long dictation: the only cue of a double-tap
    /// (its presses are taps, which play no start cue; see StartCue). A start
    /// cue still playing is cut off anyway.
    static func lock() {
        startSound?.stop()
        play(lockSound)
    }
    /// End of long dictation. A quick exit right after the double-tap would
    /// otherwise play the stop cue over the lock cue: cut both off first.
    static func finish() {
        cutOffStartAndLock()
        play(stopSound)
    }
    static func error() { NSSound.beep() }

    private static func cutOffStartAndLock() {
        startSound?.stop()
        lockSound?.stop()
    }

    private static func load(_ name: String) -> NSSound? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "m4a") else { return nil }
        return NSSound(contentsOf: url, byReference: true)
    }

    private static func play(_ sound: NSSound?) {
        guard let sound = sound else { return }
        sound.stop()   // restart cleanly if pressed again mid-play
        sound.play()
    }
}
