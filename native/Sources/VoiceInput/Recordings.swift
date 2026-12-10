import Foundation

/// Push-to-talk recordings: one WAV per recording, so a request still queued
/// in the daemon never has its file overwritten by the next recording.
/// Names carry the owning process id so a launch only cleans up files whose
/// owner is gone (another running copy of the app keeps its own files).
/// Foundation only, so native/tests/helpers can compile it without AppKit.
enum PTTRecordings {
    static let prefix = "voiceinput-ptt-"

    static func newURL(in directory: URL, pid: Int32 = getpid(), uuid: UUID = UUID()) -> URL {
        directory.appendingPathComponent("\(prefix)\(pid)-\(uuid.uuidString).wav")
    }

    /// The owner pid encoded in a recording's file name, or nil when the name
    /// is not one of ours (long-dictation segments use another prefix).
    static func ownerPID(ofFileName name: String) -> Int32? {
        guard name.hasPrefix(prefix), name.hasSuffix(".wav") else { return nil }
        let rest = name.dropFirst(prefix.count).dropLast(".wav".count)
        guard let dash = rest.firstIndex(of: "-"), UUID(uuidString: String(rest[rest.index(after: dash)...])) != nil,
              let pid = Int32(rest[..<dash]), pid > 0 else { return nil }
        return pid
    }

    /// Recordings in `directory` left behind by processes that are no longer running.
    static func stale(in directory: URL, isAlive: (Int32) -> Bool) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard let pid = ownerPID(ofFileName: name), !isAlive(pid) else { return nil }
            return directory.appendingPathComponent(name)
        }
    }

    static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    static func removeStale(in directory: URL) {
        for url in stale(in: directory, isAlive: processIsAlive) { remove(url.path) }
    }

    static func remove(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Requests sent to one daemon and not answered yet. The daemon answers in
/// order, so push-to-talk requests (no id) are matched first in, first out;
/// long-dictation segments are matched by id. Segments the session gave up
/// on (finalize timeout or abort) no longer count as pending, and their late
/// answers are to be ignored. Main queue only.
struct PendingTranscriptions {
    private(set) var recordings: [String] = []
    private(set) var segments = Set<Int>()
    private(set) var abandoned = Set<Int>()
    /// The daemon's exit was handled. Output read before the exit can still
    /// reach the main queue after it; see `dropsOutput`.
    private(set) var exited = false

    var isEmpty: Bool { recordings.isEmpty && segments.isEmpty }
    /// A push-to-talk request is still waiting for its answer.
    var hasRecordings: Bool { !recordings.isEmpty }

    mutating func sent(recording path: String) { recordings.append(path) }
    mutating func sent(segment id: Int) { segments.insert(id) }

    /// Send a request with `write`. It is counted as pending only when the
    /// write succeeded: no answer comes for a request that was never sent.
    @discardableResult mutating func send(recording path: String, write: () -> Bool) -> Bool {
        guard write() else { return false }
        sent(recording: path)
        return true
    }

    @discardableResult mutating func send(segment id: Int, write: () -> Bool) -> Bool {
        guard write() else { return false }
        sent(segment: id)
        return true
    }

    /// A push-to-talk answer (text or error) arrived; returns its WAV path.
    mutating func answeredRecording() -> String? {
        recordings.isEmpty ? nil : recordings.removeFirst()
    }

    /// A segment answer arrived. Returns false when the session already gave
    /// up on this id: the answer must be dropped, not delivered.
    @discardableResult mutating func answered(segment id: Int) -> Bool {
        if exited { return false }
        segments.remove(id)
        return abandoned.remove(id) == nil
    }

    /// Whether one line of daemon output (a decoded JSON object) is to be
    /// dropped instead of delivered. Only output that reaches the main queue
    /// after the exit is dropped, and not all of it: a push-to-talk result
    /// (`text` without `id`) is still delivered, because its WAV was deleted
    /// at the exit and the text could not be recovered otherwise. A late
    /// "ready" would mark the dead daemon usable again, a late error would
    /// replace the exit status, and a late segment's WAV stays on disk (the
    /// session logged it), so those are dropped.
    func dropsOutput(_ object: [String: Any]) -> Bool {
        guard exited else { return false }
        let isPushToTalkText = object["ready"] == nil && object["id"] == nil && object["text"] is String
        return !isPushToTalkText
    }

    /// The session stopped waiting for these segments. They stop blocking a
    /// model switch; an answer that still comes is reported as abandoned.
    mutating func abandon(segments ids: Set<Int>) {
        for id in ids where segments.remove(id) != nil { abandoned.insert(id) }
    }

    /// The daemon exited: nothing more will be answered, and output that
    /// arrives after this is dropped, except a push-to-talk result (see
    /// `dropsOutput`). Returns the
    /// push-to-talk WAVs to delete; segment WAVs belong to the session.
    mutating func daemonExited() -> [String] {
        exited = true
        let paths = recordings
        recordings.removeAll()
        segments.removeAll()
        abandoned.removeAll()
        return paths
    }
}
