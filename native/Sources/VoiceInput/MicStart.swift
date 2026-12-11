import Foundation

/// The capture engine as the main thread sees it. Every CoreAudio and
/// AVAudioEngine call runs on one serial audio queue (Recorder), so a call
/// CoreAudio never answers (seen: AVAudioEngine.inputNode stuck for minutes
/// in GetHWFormat on a virtual input device) cannot freeze the menu, the
/// hotkey or Quit. This only decides; the app dispatches the work and runs
/// a watchdog of Tuning.micStartTimeout per start, armed when the start
/// begins on the audio queue (time spent waiting behind earlier work does
/// not count). Until then a backstop of queueBackstopFactor timeouts from
/// the dispatch runs: a job ahead of the start (a start no press wants any
/// more, or a teardown) may itself be stuck, and it has no watchdog left.
///
/// Because the queue is serial, work asked for later always runs after work
/// asked for earlier: a stop asked for while a start is pending tears the
/// engine down right after that start, and a start asked for after it runs
/// after the stop. Each start has a token; answers and timeouts of a start
/// that is no longer the current one change nothing.
///
/// A stop that ends a recording (push-to-talk released, long dictation
/// ended) also takes its audio on the audio queue, after the tap is removed
/// and the engine stopped, so every buffer the tap delivered is in (a buffer
/// converting at the release is the end of the last word). It gets a token
/// from the same count and the same watchdog. If it does not come back in
/// time, the main thread takes the audio captured so far instead (the
/// fallback) and goes on with it; presses fail fast until the stop returns,
/// and its late audio is dropped: one recording, transcribed once.
struct MicStart {
    enum Phase: Equatable {
        /// No engine wanted (a teardown may still be queued).
        case idle
        /// Start `token` is on the audio queue. `wanted`: a press (held,
        /// tapped within the double-tap window, or entering long dictation)
        /// still wants its engine; false once a stop was asked for, and the
        /// engine is torn down right after the start (already queued).
        case starting(token: Int, wanted: Bool)
        case running
        /// Start `token` did not answer in time: the audio queue is stuck
        /// in CoreAudio. New presses fail at once instead of queueing more
        /// work behind it; its late answer brings the recorder back.
        case wedged(token: Int)
    }

    enum StartAction: Equatable {
        /// Run a new start on the audio queue and arm the watchdog.
        case dispatch(token: Int)
        /// A start for an earlier press is pending and still wanted: this
        /// press takes it over (the hot engine of a tap that is still starting).
        case join
        /// The engine already captures (the hot engine of a recent tap).
        case alreadyRunning
        /// The audio queue is stuck: fail now with the "not responding" message.
        case failFast
    }

    enum Answer: Equatable {
        /// The engine captures now, for the press that is waiting.
        case started
        /// The start failed (no valid format, no permission), as before.
        case failed
        /// Not the current start, or no press wants it any more (its
        /// teardown is already queued).
        case ignore
        /// The stuck start finally returned: back to idle. `tearDown`: it
        /// started an engine nobody wants, stop it.
        case recovered(tearDown: Bool)
    }

    enum Timeout: Equatable {
        case ignore
        /// Now wedged; the app ends what waited on the start.
        case notResponding(Waiter)
    }

    /// What a stuck start leaves waiting.
    enum Waiter: Equatable {
        /// A key is down for it (push-to-talk held, or the second press of
        /// a double-tap entering long dictation): fail the press like a
        /// start failure, error sound included.
        case heldPress
        /// A tap released while it started kept it wanted for the
        /// double-tap window. No key is down: end the window, error icon
        /// and the message, no sound.
        case releasedTap
        /// No press wants it any more (its teardown is queued): only the
        /// message.
        case nobody
    }

    enum StopAction: Equatable {
        /// Run stop `token` on the audio queue: it stops the engine, then
        /// takes the audio. Watchdog and backstop as for a start.
        case dispatch(token: Int)
        /// No engine runs or is about to: what was captured is all there
        /// is. Take it on the main thread now.
        case takeNow
    }

    enum StopTimeout: Equatable {
        /// Not a pending stop (answered, or fallen back already).
        case ignore
        /// The stop took the audio already: it is past every CoreAudio
        /// call and its answer is on the way to the main thread. Wait for it.
        case answerComing
        /// The main thread took the audio captured so far: go on with it.
        /// The recorder counts as stuck until the stop returns.
        case fellBack
    }

    enum StopAnswer: Equatable {
        /// In time: its audio is the recording.
        case deliver
        /// After its fallback: drop its audio (the fallback was used). It
        /// no longer holds the recorder up.
        case late
        /// Not a stop of ours.
        case ignore
    }

    /// The dispatch-time backstop, in watchdog timeouts (see above).
    static let queueBackstopFactor = 2.0

    private(set) var phase: Phase = .idle
    private var lastToken = 0
    /// Stops that take a recording, on the audio queue and not answered yet.
    private(set) var pendingStops: Set<Int> = []
    /// Stops that did not answer in time (fallen back), until they answer.
    private(set) var stuckStops: Set<Int> = []

    /// The audio queue is stuck in CoreAudio: a start or a stop did not
    /// answer in time and has not answered since.
    var isWedged: Bool {
        if case .wedged = phase { return true }
        return !stuckStops.isEmpty
    }

    /// A recording is still being taken on the audio queue.
    var stopsPending: Bool { !pendingStops.isEmpty }

    var isRunning: Bool { phase == .running }

    /// An engine runs now or is about to (a pending start).
    var engineMayRun: Bool {
        switch phase {
        case .running, .starting: return true
        case .idle, .wedged: return false
        }
    }

    /// A press (push-to-talk or long-dictation entry) needs the engine.
    mutating func requestStart() -> StartAction {
        // A stuck stop holds the queue: a start would wait behind it.
        if !stuckStops.isEmpty { return .failFast }
        switch phase {
        case .running:
            return .alreadyRunning
        case .starting(let token, true):
            phase = .starting(token: token, wanted: true)
            return .join
        case .wedged:
            return .failFast
        case .idle, .starting(_, false):
            lastToken += 1
            phase = .starting(token: lastToken, wanted: true)
            return .dispatch(token: lastToken)
        }
    }

    /// Nobody needs the engine any more (push-to-talk released, the
    /// double-tap window ran out, long dictation ended). True: queue a
    /// teardown. While wedged nothing is queued; the late answer tears down.
    mutating func requestStop() -> Bool {
        switch phase {
        case .running:
            phase = .idle
            return true
        case .starting(let token, true):
            phase = .starting(token: token, wanted: false)
            return true
        case .starting(_, false), .idle, .wedged:
            return false
        }
    }

    /// A recording ends (push-to-talk released, long dictation ended): like
    /// requestStop, and the audio until the engine stops is the recording.
    mutating func requestStopAndTake() -> StopAction {
        guard requestStop() else { return .takeNow }
        lastToken += 1
        pendingStops.insert(lastToken)
        return .dispatch(token: lastToken)
    }

    /// Stop `token` is still out and was not given up on: its watchdog
    /// (armed when it begins) or a fallback still applies.
    func stopPending(token: Int) -> Bool {
        pendingStops.contains(token)
    }

    /// The watchdog (or the backstop) of stop `token` fired. `tookOver`:
    /// the main thread took the audio before the stop did (Recorder decides
    /// that under its lock; ask only while stopPending).
    mutating func stopTimedOut(token: Int, tookOver: Bool) -> StopTimeout {
        guard pendingStops.contains(token) else { return .ignore }
        guard tookOver else { return .answerComing }
        pendingStops.remove(token)
        stuckStops.insert(token)
        return .fellBack
    }

    /// Stop `token` returned with the audio it took.
    mutating func stopAnswered(token: Int) -> StopAnswer {
        if pendingStops.remove(token) != nil { return .deliver }
        if stuckStops.remove(token) != nil { return .late }
        return .ignore
    }

    /// Start `token` returned on the audio queue (`ok`: the engine captures).
    mutating func answered(token: Int, ok: Bool) -> Answer {
        switch phase {
        case .starting(token, let wanted):
            if !wanted { phase = .idle; return .ignore }
            phase = ok ? .running : .idle
            return ok ? .started : .failed
        case .wedged(token):
            phase = .idle
            return .recovered(tearDown: ok)
        default:
            return .ignore
        }
    }

    /// Start `token` began on the audio queue: the work ahead of it is
    /// done. True: replace its dispatch-time backstop with the watchdog.
    /// False: a stale start, or the backstop already fired.
    func began(token: Int) -> Bool {
        if case .starting(token, _) = phase { return true }
        return false
    }

    /// The watchdog (or the backstop) of start `token` fired. `keyDown`: a
    /// press of the right Command key is still down for the engine.
    mutating func timedOut(token: Int, keyDown: Bool) -> Timeout {
        guard case .starting(token, let wanted) = phase else { return .ignore }
        phase = .wedged(token: token)
        if !wanted { return .notResponding(.nobody) }
        return .notResponding(keyDown ? .heldPress : .releasedTap)
    }
}
