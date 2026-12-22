import Foundation

/// Push-to-talk recordings: one WAV per recording, so a request still queued
/// in the daemon never has its file overwritten by the next recording.
/// Names carry the owning process id so a launch only touches files whose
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

    static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    static func remove(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Long-dictation segment WAVs: `voiceinput-seg-<pid>-<session>-<index>.wav`
/// (Recorder). The pid lets a later launch recover them like push-to-talk
/// WAVs; names without it (older builds) are never touched.
enum SegmentRecordings {
    static let prefix = "voiceinput-seg-"

    static func fileName(pid: Int32 = getpid(), session: String, index: Int) -> String {
        "\(prefix)\(pid)-\(session)-\(index).wav"
    }

    /// The owner pid, or nil when the name is not exactly one of ours.
    static func ownerPID(ofFileName name: String) -> Int32? {
        guard name.hasPrefix(prefix), name.hasSuffix(".wav") else { return nil }
        let parts = name.dropFirst(prefix.count).dropLast(".wav".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let pid = Int32(parts[0]), pid > 0, String(pid) == parts[0],
              !parts[1].isEmpty, parts[1].allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLowercase) }),
              let index = Int(parts[2]), index > 0, String(index) == parts[2] else { return nil }
        return pid
    }
}

/// Recordings an earlier run left in the temporary folder: push-to-talk WAVs
/// and segments whose owning process is gone (it quit or crashed before
/// their text came). They are recovered into FailedRecordings at launch, not
/// deleted: the audio may be all that is left of what the user said.
enum LeftoverRecordings {
    static func ownerPID(ofFileName name: String) -> Int32? {
        PTTRecordings.ownerPID(ofFileName: name) ?? SegmentRecordings.ownerPID(ofFileName: name)
    }

    /// Regular files in `directory` with one of our names whose owner is gone.
    static func stale(in directory: URL, isAlive: (Int32) -> Bool) -> [URL] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted().compactMap { name in
            guard let pid = ownerPID(ofFileName: name), !isAlive(pid) else { return nil }
            let url = directory.appendingPathComponent(name)
            guard (try? fm.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular else { return nil }
            return url
        }
    }

    /// Move them into `failed`. Returns what happened to them.
    @discardableResult
    static func recover(in directory: URL, into failed: URL = FailedRecordings.directory,
                        isAlive: (Int32) -> Bool = PTTRecordings.processIsAlive) -> KeepTally {
        var tally = KeepTally()
        for url in stale(in: directory, isAlive: isAlive) {
            let kept = FailedRecordings.keep(url.path, in: failed)
            tally.add(kept)
            NSLog("VoiceInput: recording left by an earlier run %@: %@",
                  kept == nil ? "could not be recovered" : "recovered", kept?.path ?? url.path)
        }
        return tally
    }
}

/// What became of recordings that were to be kept (FailedRecordings.keep):
/// how many are saved, and how many could not be (no space, the folder
/// cannot be made). What the user is told is counted from this, not from how
/// many were meant to be kept.
struct KeepTally: Equatable {
    var saved = 0
    var notSaved = 0

    var total: Int { saved + notSaved }

    mutating func add(_ kept: URL?) {
        if kept != nil { saved += 1 } else { notSaved += 1 }
    }

    static func + (lhs: KeepTally, rhs: KeepTally) -> KeepTally {
        KeepTally(saved: lhs.saved + rhs.saved, notSaved: lhs.notSaved + rhs.notSaved)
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

    /// The request for this recording turned out not to be sent (the write
    /// failed after it was queued). Returns false when it was not pending:
    /// already answered, or the exit took it.
    mutating func failed(recording path: String) -> Bool {
        guard let index = recordings.firstIndex(of: path) else { return false }
        recordings.remove(at: index)
        return true
    }

    /// The same for a segment. Returns true when the session still waits
    /// for it (it is to be told the segment failed), false when it was
    /// abandoned already or is unknown.
    mutating func failed(segment id: Int) -> Bool {
        if abandoned.remove(id) != nil { return false }
        return segments.remove(id) != nil
    }

    /// A new worker process took over (Daemon.recycle): the abandoned
    /// requests were not sent to it, so no answer will come for them.
    mutating func forgetAbandoned() {
        abandoned.removeAll()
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

/// Recordings whose transcription failed: an error answer, the transcription
/// service ending (crash, timeout, quit) before it answered, or a
/// long-dictation segment that never got its text. They are moved here
/// instead of deleted so the audio is not lost, but the folder stays small:
/// at most `maxCount` files, none older than `maxAge`, pruned whenever one is
/// kept and at launch. Default folder: ~/Library/Application Support/
/// VoiceInput/Failed Recordings (VOICEINPUT_FAILED_DIR overrides it, for
/// tests). Main queue or any one thread at a time.
enum FailedRecordings {
    static let maxCount = 20
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60
    static let environmentKey = "VOICEINPUT_FAILED_DIR"

    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment[environmentKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VoiceInput/Failed Recordings", isDirectory: true)
    }

    /// Move the WAV at `path` into `directory`. Returns where it went, or nil
    /// when it could not be kept (it is then left where it was).
    @discardableResult
    static func keep(_ path: String, in directory: URL = directory, now: Date = Date()) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return nil }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            NSLog("VoiceInput: cannot create %@: %@", directory.path, error.localizedDescription)
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let target = directory.appendingPathComponent(
            "\(formatter.string(from: now))-\(URL(fileURLWithPath: path).lastPathComponent)")
        do {
            try fm.moveItem(atPath: path, toPath: target.path)
        } catch {
            do {
                try fm.copyItem(atPath: path, toPath: target.path)
                try? fm.removeItem(atPath: path)
            } catch {
                NSLog("VoiceInput: cannot keep failed recording %@: %@", path, error.localizedDescription)
                return nil
            }
        }
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: target.path)
        prune(in: directory, now: now)
        return target
    }

    /// Whether `name` is one keep() gives: "yyyyMMdd-HHmmss-" and a
    /// recording name of this app (push-to-talk or segment, any version).
    /// Only such files are ever pruned; anything else in the folder is left.
    static func isKeptName(_ name: String) -> Bool {
        let chars = Array(name)
        guard chars.count > 16, chars[8] == "-", chars[15] == "-",
              chars[0..<8].allSatisfy({ $0.isASCII && $0.isNumber }),
              chars[9..<15].allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        let original = String(chars[16...])
        guard original.hasSuffix(".wav"),
              original.hasPrefix(PTTRecordings.prefix) || original.hasPrefix(SegmentRecordings.prefix) else { return false }
        let middle = original.dropFirst(PTTRecordings.prefix.count).dropLast(".wav".count)
        return !middle.isEmpty && middle.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Remove kept WAVs beyond the newest `maxCount` and any older than
    /// `maxAge`. Only regular files named by keep() (isKeptName) count and
    /// are removed; folders, links and other files are left alone.
    static func prune(in directory: URL = directory, now: Date = Date()) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let files: [(URL, Date)] = names.filter(isKeptName).compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let date = attributes[.modificationDate] as? Date else { return nil }
            return (url, date)
        }
        for (index, (url, date)) in files.sorted(by: { $0.1 > $1.1 }).enumerated()
        where index >= maxCount || now.timeIntervalSince(date) > maxAge {
            try? fm.removeItem(at: url)
        }
    }
}

/// Deadlines for the transcription worker's answers. The worker answers one
/// request at a time, in the order sent, so only the oldest unanswered
/// request is timed: it gets its budget from when the worker could start on
/// it (sent, the worker became ready, or the answer before it came). Past
/// that the worker is stuck and is ended (Daemon). Main queue only.
///
/// Two kinds of time are kept apart:
/// - compute budget (`budget`): how long a request someone still waits for
///   may run before the worker counts as stuck and is killed;
/// - abandoned grace: once nobody waits for a request any more (the session
///   gave up on a segment), it may keep the worker busy only that much
///   longer (`abandonedHeadOverdue`); then the worker is replaced, so an
///   abandoned segment never computes for its full budget and never holds up
///   a request queued behind it.
struct RequestClock {
    enum Key: Hashable { case recording(String), segment(Int) }

    private(set) var queue: [(key: Key, budget: TimeInterval)] = []
    private(set) var headSince: Date?
    private(set) var abandonedAt: [Key: Date] = [:]
    private var ready = false

    /// Generous: a model on a busy Mac takes a fraction of the audio length.
    static func budget(audioSeconds: Double) -> TimeInterval { 60 + max(0, audioSeconds) }

    /// Audio length of a 16 kHz mono 16-bit WAV (Recorder's format) by size.
    static func audioSeconds(wavPath: String) -> Double {
        let size = (try? FileManager.default.attributesOfItem(atPath: wavPath))?[.size] as? NSNumber
        return max(0, Double((size?.int64Value ?? 0) - 44) / 32000)
    }

    var isEmpty: Bool { queue.isEmpty }

    mutating func sent(_ key: Key, budget: TimeInterval, now: Date = Date()) {
        queue.append((key, budget))
        if queue.count == 1 && ready { headSince = now }
    }

    mutating func becameReady(now: Date = Date()) {
        ready = true
        if !queue.isEmpty { headSince = now }
    }

    mutating func answered(_ key: Key, now: Date = Date()) {
        abandonedAt[key] = nil
        guard let index = queue.firstIndex(where: { $0.key == key }) else { return }
        queue.remove(at: index)
        if index == 0 { headSince = queue.isEmpty || !ready ? nil : now }
    }

    /// Nobody waits for these any more (only those still queued count).
    mutating func abandon(_ keys: [Key], now: Date = Date()) {
        for key in keys where abandonedAt[key] == nil && queue.contains(where: { $0.key == key }) {
            abandonedAt[key] = now
        }
    }

    /// The oldest request is abandoned and has kept the worker busy for
    /// more than `grace` since both it was abandoned and the worker could
    /// start on it. Not before the worker is ready: it skips abandoned
    /// requests it has not started.
    func abandonedHeadOverdue(grace: TimeInterval, now: Date = Date()) -> Bool {
        guard let head = queue.first, let since = headSince, let abandoned = abandonedAt[head.key] else { return false }
        return now.timeIntervalSince(max(since, abandoned)) > grace
    }

    /// The oldest request has waited longer than its budget.
    func overdue(now: Date = Date()) -> Bool {
        guard let head = queue.first, let since = headSince else { return false }
        return now.timeIntervalSince(since) > head.budget
    }

    mutating func reset() {
        queue.removeAll()
        headSince = nil
        abandonedAt.removeAll()
    }

    /// A new worker process starts: nothing is timed until it is ready.
    mutating func restart() {
        reset()
        ready = false
    }
}
