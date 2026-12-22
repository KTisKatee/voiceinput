import Foundation

/// Writes request lines to a transcription worker's stdin on its own serial
/// queue, so the main thread never waits on the pipe: a worker that stopped
/// reading (hung, stopped, still loading with a full pipe) cannot freeze the
/// menu bar, and the Daemon's deadline timer keeps running and can kill it.
///
/// At most `maxBacklog` lines wait to be written; past that `send` refuses
/// at once (the caller treats the request as not sent). A line that cannot be
/// written (the worker is gone: EPIPE, as SIGPIPE is ignored) is reported to
/// `onFailure` on the main queue with its tag, and so is every line queued
/// after it. Foundation only (native/tests/helpers compiles it). Main queue
/// only, except the writes.
final class RequestWriter {
    static let defaultMaxBacklog = 64

    /// Lines queued and not yet written (or failed).
    private(set) var backlog = 0
    /// A write failed: nothing more is sent.
    private(set) var broken = false
    private(set) var closed = false
    let maxBacklog: Int
    /// Main queue: the line with this tag was not written. Lines without a
    /// tag (control lines) are not reported.
    var onFailure: ((RequestClock.Key) -> Void)?

    private let handle: FileHandle
    private let queue = DispatchQueue(label: "voiceinput.worker-stdin", qos: .userInitiated)
    /// Set on `queue` after the first failed write.
    private var queueBroken = false

    init(handle: FileHandle, maxBacklog: Int = RequestWriter.defaultMaxBacklog) {
        self.handle = handle
        self.maxBacklog = maxBacklog
    }

    /// Queue one line (a newline is added). False when it was refused: the
    /// writer is closed or broken, or the backlog is full. True means queued,
    /// not written: a failure comes later through onFailure.
    func send(_ line: Data, tag: RequestClock.Key?) -> Bool {
        guard !closed, !broken, backlog < maxBacklog else { return false }
        backlog += 1
        let data = line + Data([0x0A])
        queue.async { [self] in
            var ok = false
            if !queueBroken {
                do {
                    try handle.write(contentsOf: data)
                    ok = true
                } catch {
                    queueBroken = true
                    NSLog("VoiceInput: request not written to the transcription worker: %@", error.localizedDescription)
                }
            }
            DispatchQueue.main.async { [self] in
                backlog -= 1
                if !ok {
                    broken = true
                    if let tag { onFailure?(tag) }
                }
            }
        }
        return true
    }

    /// Close the pipe after the lines already queued (the worker then sees
    /// EOF). A write stuck on a full pipe holds this up until the worker
    /// reads or is killed.
    func close() {
        guard !closed else { return }
        closed = true
        queue.async { [handle] in try? handle.close() }
    }
}
