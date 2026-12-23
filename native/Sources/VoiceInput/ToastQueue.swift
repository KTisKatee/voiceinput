import Foundation

/// Which floating message is up, and until when. Times are seconds on any
/// steady clock. Three kinds of message:
/// - show: up for `visibleTime`, replaces what is on screen at once;
/// - hold: stays until it is released (the model is loading). A `show` covers
///   it, and it comes back afterwards if it is still held;
/// - announce: the good end of a hold ("ready"). Waits for the message on
///   screen, and goes away when a recording starts (makeWay).
struct ToastQueue {
    static let visibleTime: TimeInterval = 2.5
    /// A hold released sooner than this never appears: a model check that
    /// goes straight on to the download window must not flash.
    static let holdDelay: TimeInterval = 0.15
    /// Once on screen, a held message stays at least this long, so it can be
    /// read. Only the message is late, never what it is about.
    static let holdMinimum: TimeInterval = 1.0

    private struct Timed {
        let text: String
        let until: TimeInterval
        var announced = false
    }
    private var held: (text: String, from: TimeInterval)?
    /// When the held message last came on screen; nil while it is not.
    private var heldSince: TimeInterval?
    /// A `show` or `announce` message.
    private var timed: Timed?
    /// A released message that has not been up for holdMinimum yet.
    private var lingering: Timed?
    private var announcement: String?

    /// The message on screen after the last call.
    private(set) var current: String?

    /// When `advance` has something to do next, if nothing else happens.
    var nextChange: TimeInterval? {
        if let timed { return timed.until }
        if let lingering { return lingering.until }
        if let held, heldSince == nil { return held.from }
        return nil
    }

    mutating func show(_ text: String, now: TimeInterval) {
        lingering = nil
        timed = Timed(text: text, until: now + Self.visibleTime)
        advance(now: now)
    }

    mutating func hold(_ text: String, now: TimeInterval) {
        if held?.text != text {
            // In place of a message about the same (another held text, one
            // just released, "ready"): no delay.
            let visible = heldSince != nil || lingering != nil || timed?.announced == true
            held = (text, visible ? now : held?.from ?? now + Self.holdDelay)
            heldSince = nil
        }
        // "Ready" is not true any more.
        lingering = nil
        announcement = nil
        if timed?.announced == true { timed = nil }
        advance(now: now)
    }

    /// atOnce: without waiting for holdMinimum (a window took over).
    mutating func release(atOnce: Bool, now: TimeInterval) {
        if let held, let heldSince, !atOnce, heldSince + Self.holdMinimum > now {
            lingering = Timed(text: held.text, until: heldSince + Self.holdMinimum)
        } else if atOnce {
            lingering = nil
        }
        held = nil
        heldSince = nil
        advance(now: now)
    }

    mutating func announce(_ text: String, now: TimeInterval) {
        announcement = text
        advance(now: now)
    }

    /// A recording starts (or "ready" is over): no announcement, and no
    /// released message that is only still up to be read.
    mutating func makeWay(now: TimeInterval) {
        lingering = nil
        announcement = nil
        if timed?.announced == true { timed = nil }
        advance(now: now)
    }

    /// A press asks why nothing is recorded, and the held message says it:
    /// put it up now if it is still waiting for holdDelay. A message covering
    /// it is left alone; the held one follows. False: nothing is held.
    mutating func answerWithHeld(now: TimeInterval) -> Bool {
        guard let held else { return false }
        if held.from > now { self.held = (held.text, now) }
        advance(now: now)
        return true
    }

    mutating func clear() {
        self = ToastQueue()
    }

    mutating func advance(now: TimeInterval) {
        if let until = timed?.until, until <= now { timed = nil }
        if let until = lingering?.until, until <= now { lingering = nil }
        if timed == nil, lingering == nil, held == nil, let text = announcement {
            announcement = nil
            timed = Timed(text: text, until: now + Self.visibleTime, announced: true)
        }
        if let message = timed ?? lingering {
            heldSince = nil
            current = message.text
        } else if let held, held.from <= now {
            if heldSince == nil { heldSince = now }
            current = held.text
        } else {
            current = nil
        }
    }
}

/// Runs a ToastQueue: hands each change of the message to `render` (nil: take
/// it away) and wakes up when the queue has something to do. Knows no
/// window, so the tests run it as it is. Main thread only.
final class ToastPresenter {
    typealias Schedule = (TimeInterval, DispatchWorkItem) -> Void

    private var queue = ToastQueue()
    private var rendered: String?
    private var wake: DispatchWorkItem?
    private let clock: () -> TimeInterval
    private let schedule: Schedule
    private let render: (String?) -> Void

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping Schedule = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) },
         render: @escaping (String?) -> Void) {
        self.clock = clock
        self.schedule = schedule
        self.render = render
    }

    var current: String? { queue.current }

    func show(_ text: String) { update { $0.show(text, now: $1) } }
    func hold(_ text: String) { update { $0.hold(text, now: $1) } }
    func release(atOnce: Bool) { update { $0.release(atOnce: atOnce, now: $1) } }
    func announce(_ text: String) { update { $0.announce(text, now: $1) } }
    func makeWay() { update { $0.makeWay(now: $1) } }
    func answerWithHeld() -> Bool { update { $0.answerWithHeld(now: $1) } }
    func clear() { update { queue, _ in queue.clear() } }

    private func update<T>(_ change: (inout ToastQueue, TimeInterval) -> T) -> T {
        let now = clock()
        let result = change(&queue, now)
        if queue.current != rendered {
            rendered = queue.current
            render(rendered)
        }
        wake?.cancel()
        wake = nil
        if let next = queue.nextChange {
            let work = DispatchWorkItem { [weak self] in self?.update { $0.advance(now: $1) } }
            wake = work
            schedule(max(0, next - now), work)
        }
        return result
    }
}
