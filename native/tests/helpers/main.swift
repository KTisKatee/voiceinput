// Checks for the Foundation-only helpers in Sources/VoiceInput/Recordings.swift,
// StartupPolicy.swift, ToastQueue.swift, L10n.swift, MicStart.swift, RequestWriter.swift and
// ModelDownloader.swift (ModelInstall). `swift test` cannot run without Xcode, so
// tests/test_swift_helpers.py compiles this file together with them and runs
// the result.
// Exits 1 if any check fails.
import Foundation

var failures = 0
var checks = 0
func check(_ condition: Bool, _ label: String, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL line \(line): \(label)")
    }
}

let temporary = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

// One file per recording, named for the owning process.
let first = PTTRecordings.newURL(in: temporary)
let second = PTTRecordings.newURL(in: temporary)
check(first != second, "two recordings get different files")
check(first.deletingLastPathComponent().standardizedFileURL == temporary.standardizedFileURL,
      "recording lives in the given directory")
check(first.lastPathComponent.hasPrefix("voiceinput-ptt-\(getpid())-"), "name carries the pid")
check(first.pathExtension == "wav", "recording is a .wav")
check(PTTRecordings.ownerPID(ofFileName: first.lastPathComponent) == getpid(), "pid parses back")

// Only our own names are recognized.
let uuid = UUID().uuidString
check(PTTRecordings.ownerPID(ofFileName: "voiceinput-ptt-42-\(uuid).wav") == 42, "plain name")
check(PTTRecordings.ownerPID(ofFileName: "voiceinput.wav") == nil, "old fixed name is not ours")
check(PTTRecordings.ownerPID(ofFileName: "voiceinput-seg-abc-1.wav") == nil, "segment files are not touched")
check(PTTRecordings.ownerPID(ofFileName: "voiceinput-ptt-42-\(uuid).wav.part") == nil, "other suffix")
check(PTTRecordings.ownerPID(ofFileName: "voiceinput-ptt-x-\(uuid).wav") == nil, "non-numeric pid")
check(PTTRecordings.ownerPID(ofFileName: "voiceinput-ptt-0-\(uuid).wav") == nil, "pid 0")
check(PTTRecordings.ownerPID(ofFileName: "voiceinput-ptt-42-notauuid.wav") == nil, "bad uuid")

// Segment names carry the pid too (new format); old ones are not ours.
check(SegmentRecordings.fileName(pid: 42, session: "k3x9", index: 7) == "voiceinput-seg-42-k3x9-7.wav", "segment name")
check(SegmentRecordings.ownerPID(ofFileName: "voiceinput-seg-42-k3x9-7.wav") == 42, "segment pid parses back")
check(SegmentRecordings.ownerPID(ofFileName: "voiceinput-seg-abc-1.wav") == nil, "old segment name (no pid) is not touched")
check(SegmentRecordings.ownerPID(ofFileName: "voiceinput-seg-42-K3X9-7.wav") == nil, "upper-case session is not generated")
check(SegmentRecordings.ownerPID(ofFileName: "voiceinput-seg-42-k3x9-0.wav") == nil, "index 0 is not generated")
check(SegmentRecordings.ownerPID(ofFileName: "voiceinput-seg-042-k3x9-1.wav") == nil, "padded pid is not generated")
check(SegmentRecordings.ownerPID(ofFileName: "voiceinput-seg-42-k3x9-1.wav.tmp") == nil, "other suffix")

// A launch recovers leftover recordings whose owner is gone into
// FailedRecordings (never deletes them); live owners', foreign and old-format
// files, and anything that is not a regular file, stay.
let fm = FileManager.default
do {
    let leftovers = temporary.appendingPathComponent("leftovers", isDirectory: true)
    let failed = temporary.appendingPathComponent("leftovers-failed", isDirectory: true)
    try? fm.createDirectory(at: leftovers, withIntermediateDirectories: true)
    let dead = PTTRecordings.newURL(in: leftovers, pid: 111)
    let alive = PTTRecordings.newURL(in: leftovers, pid: 222)
    let deadSegment = leftovers.appendingPathComponent(SegmentRecordings.fileName(pid: 111, session: "ab12", index: 3))
    let aliveSegment = leftovers.appendingPathComponent(SegmentRecordings.fileName(pid: 222, session: "ab12", index: 1))
    let oldSegment = leftovers.appendingPathComponent("voiceinput-seg-abc-1.wav")
    let legacy = leftovers.appendingPathComponent("voiceinput.wav")
    let folder = PTTRecordings.newURL(in: leftovers, pid: 111)
    for url in [dead, alive, deadSegment, aliveSegment, oldSegment, legacy] { fm.createFile(atPath: url.path, contents: Data([1])) }
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let stale = LeftoverRecordings.stale(in: leftovers, isAlive: { $0 == 222 })
    check(Set(stale.map(\.lastPathComponent)) == [dead.lastPathComponent, deadSegment.lastPathComponent],
          "only the dead owner's regular files are stale (\(stale.map(\.lastPathComponent)))")
    let tally = LeftoverRecordings.recover(in: leftovers, into: failed, isAlive: { $0 == 222 })
    check(tally == KeepTally(saved: 2, notSaved: 0), "two recovered (\(tally))")
    let recovered = (try? fm.contentsOfDirectory(atPath: failed.path)) ?? []
    check(recovered.contains { $0.hasSuffix(dead.lastPathComponent) }
          && recovered.contains { $0.hasSuffix(deadSegment.lastPathComponent) }, "moved into FailedRecordings")
    check(!fm.fileExists(atPath: dead.path) && !fm.fileExists(atPath: deadSegment.path), "moved, not copied")
    for url in [alive, aliveSegment, oldSegment, legacy, folder] {
        check(fm.fileExists(atPath: url.path), "left alone: \(url.lastPathComponent)")
    }
    // A folder that cannot be made: nothing is lost, it is counted as not saved.
    let blocker = temporary.appendingPathComponent("leftovers-blocker")
    fm.createFile(atPath: blocker.path, contents: Data([1]))
    let another = PTTRecordings.newURL(in: leftovers, pid: 333)
    fm.createFile(atPath: another.path, contents: Data([1]))
    let blocked = LeftoverRecordings.recover(in: leftovers, into: blocker.appendingPathComponent("sub"), isAlive: { $0 != 333 })
    check(blocked == KeepTally(saved: 0, notSaved: 1) && fm.fileExists(atPath: another.path),
          "not recoverable: counted as not saved, file stays")
}
check(PTTRecordings.processIsAlive(getpid()), "this process is alive")
PTTRecordings.remove(temporary.appendingPathComponent("missing.wav").path)  // no crash

// What the user is told is counted from what keep() did.
do {
    var tally = KeepTally()
    tally.add(URL(fileURLWithPath: "/kept.wav"))
    tally.add(nil)
    tally.add(URL(fileURLWithPath: "/kept2.wav"))
    check(tally == KeepTally(saved: 2, notSaved: 1) && tally.total == 3, "tally counts results")
    check(tally + KeepTally(saved: 1, notSaved: 1) == KeepTally(saved: 3, notSaved: 2), "tallies add up")
}

// Pending requests: push-to-talk answers come back in order.
var pending = PendingTranscriptions()
check(pending.isEmpty, "starts empty")
pending.sent(recording: "/a.wav")
pending.sent(recording: "/b.wav")
check(!pending.isEmpty, "pending after a recording is sent")
check(pending.answeredRecording() == "/a.wav", "first answer matches the first recording")
check(!pending.isEmpty, "second still pending")
check(pending.answeredRecording() == "/b.wav", "second answer matches the second recording")
check(pending.isEmpty, "empty after both answers")
check(pending.answeredRecording() == nil, "unexpected answer is ignored")

// Segments are matched by id and count as pending too.
pending.sent(segment: 7)
check(!pending.isEmpty, "segment keeps it pending")
pending.answered(segment: 8)
check(!pending.isEmpty, "a different id does not clear it")
pending.answered(segment: 7)
check(pending.isEmpty, "matching id clears it")

// Abandoned segments (finalize timeout/abort) stop blocking a model switch;
// their late answers are reported so the caller drops them.
pending.sent(segment: 10)
pending.sent(segment: 11)
pending.abandon(segments: [10, 12])
check(!pending.isEmpty, "a segment not abandoned is still pending")
pending.abandon(segments: [11])
check(pending.isEmpty, "abandoned segments no longer count as pending")
check(pending.answered(segment: 10) == false, "late answer for an abandoned segment is dropped")
check(pending.answered(segment: 10) == true, "the drop is reported only once")
check(pending.answered(segment: 12) == true, "abandoning an id never sent does not drop its answer")
pending.sent(segment: 13)
check(pending.answered(segment: 13) == true, "a live segment answer is delivered")
pending.sent(recording: "/e.wav")
pending.abandon(segments: [99])
check(!pending.isEmpty, "abandoning segments leaves recordings pending")
check(pending.answeredRecording() == "/e.wav", "recording still answered in order")
pending.sent(segment: 14)
pending.abandon(segments: [14])
_ = pending.daemonExited()
check(pending.abandoned.isEmpty, "daemon exit forgets abandoned ids")

// Daemon exit: everything is cleared, only recordings are returned for deletion.
pending.sent(recording: "/c.wav")
pending.sent(segment: 9)
pending.sent(recording: "/d.wav")
check(pending.daemonExited() == ["/c.wav", "/d.wav"], "exit returns unanswered recordings")
check(pending.isEmpty, "exit clears everything")

// Output that reaches the main queue after the exit is dropped: Daemon
// checks `exited` before delivering ready/text/error, and a segment answer
// is refused even for an id it never sent.
var crashed = PendingTranscriptions()
check(!crashed.exited, "a new daemon has not exited")
crashed.sent(segment: 30)
check(crashed.answered(segment: 30) == true, "an answer before the exit is delivered")
crashed.sent(segment: 31)
_ = crashed.daemonExited()
check(crashed.exited, "exit is remembered")
check(crashed.answered(segment: 31) == false, "a segment answer after the exit is dropped")
check(crashed.answered(segment: 32) == false, "any segment id after the exit is dropped")
check(crashed.answeredRecording() == nil, "no recording is answered after the exit")

// Which daemon output lines are dropped (Daemon.handle asks before delivering).
// Before the exit nothing is dropped; after it only a push-to-talk result
// (text, no id) still gets through, since its WAV was deleted at the exit.
let readyLine: [String: Any] = ["ready": true]
let textLine: [String: Any] = ["text": "hello"]
let emptyTextLine: [String: Any] = ["text": ""]
let errorLine: [String: Any] = ["error": "boom"]
let segmentLine: [String: Any] = ["id": 5, "text": "seg"]
let segmentErrorLine: [String: Any] = ["id": 5, "error": "boom"]
let live = PendingTranscriptions()
for line in [readyLine, textLine, errorLine, segmentLine, segmentErrorLine] {
    check(!live.dropsOutput(line), "nothing is dropped before the exit: \(line)")
}
check(!crashed.dropsOutput(textLine), "a push-to-talk result after the exit is delivered")
check(!crashed.dropsOutput(emptyTextLine), "an empty push-to-talk result after the exit is delivered")
check(crashed.dropsOutput(readyLine), "ready after the exit is dropped: the dead daemon stays unusable")
check(crashed.dropsOutput(["ready": false]), "any ready line after the exit is dropped")
check(crashed.dropsOutput(errorLine), "an error after the exit is dropped")
check(crashed.dropsOutput(segmentLine), "a segment result after the exit is dropped")
check(crashed.dropsOutput(segmentErrorLine), "a segment error after the exit is dropped")
check(crashed.dropsOutput(["text": 3]), "a non-string text after the exit is dropped")
check(crashed.dropsOutput([:]), "an empty object after the exit is dropped")

// A request is pending only if it was actually written to the daemon.
var sending = PendingTranscriptions()
var writes = 0
check(sending.send(recording: "/f.wav", write: { writes += 1; return false }) == false,
      "failed recording send is reported")
check(writes == 1, "send tries the write once")
check(sending.isEmpty && !sending.hasRecordings, "failed recording send leaves nothing pending")
check(sending.answeredRecording() == nil, "no answer is expected for an unsent recording")
check(sending.send(segment: 20, write: { false }) == false, "failed segment send is reported")
check(sending.isEmpty, "failed segment send leaves nothing pending")
check(sending.answered(segment: 20) == true, "an unsent segment was never abandoned")
check(sending.send(recording: "/g.wav", write: { true }), "successful recording send")
check(sending.hasRecordings, "sent recording is pending")
check(sending.send(recording: "/h.wav", write: { false }) == false, "a later failed send")
check(sending.answeredRecording() == "/g.wav", "a failed send does not shift the answer order")
check(sending.answeredRecording() == nil, "the failed recording was never queued")
check(sending.send(segment: 21, write: { true }), "successful segment send")
check(!sending.isEmpty, "sent segment is pending")
check(!sending.hasRecordings, "a pending segment is not a pending recording")
sending.answered(segment: 21)
check(sending.isEmpty, "segment answered")

// A write that fails after the request was queued: the request stops being
// pending, a segment the session still waits for is reported, an abandoned one
// is not, and a request already gone (answered, exit) is not reported twice.
do {
    var late = PendingTranscriptions()
    late.sent(recording: "/p.wav")
    late.sent(recording: "/q.wav")
    check(late.failed(recording: "/q.wav"), "a queued recording fails")
    check(!late.failed(recording: "/q.wav"), "only once")
    check(late.answeredRecording() == "/p.wav" && late.answeredRecording() == nil, "the other keeps its place")
    late.sent(segment: 40)
    late.sent(segment: 41)
    late.abandon(segments: [41])
    check(late.failed(segment: 40), "a wanted segment fails: tell the session")
    check(!late.failed(segment: 41), "an abandoned one does not")
    check(!late.failed(segment: 41) && !late.failed(segment: 99), "unknown ids are not reported")
    check(late.isEmpty && late.abandoned.isEmpty, "nothing left")
    late.sent(recording: "/r.wav")
    _ = late.daemonExited()
    check(!late.failed(recording: "/r.wav"), "after the exit took it: not reported again")
    var recycled = PendingTranscriptions()
    recycled.sent(segment: 50)
    recycled.abandon(segments: [50])
    recycled.forgetAbandoned()
    check(recycled.abandoned.isEmpty && recycled.isEmpty, "a new worker forgets abandoned ids")
}

// hasRecordings (keeps the push-to-talk "working" icon) follows the queue.
var icon = PendingTranscriptions()
icon.sent(recording: "/i.wav")
icon.sent(recording: "/j.wav")
_ = icon.answeredRecording()
check(icon.hasRecordings, "one of two answered: still working")
_ = icon.answeredRecording()
check(!icon.hasRecordings, "both answered: idle")
icon.sent(recording: "/k.wav")
_ = icon.daemonExited()
check(!icon.hasRecordings, "daemon exit clears pending recordings")

// Startup model: a saved choice wins; otherwise a model already on this Mac
// is used and remembered (the build default if both are there); only a Mac
// with no model asks.
let small = "Qwen3-ASR-0.6B-MLX-8bit"
let large = "Qwen3-ASR-1.7B-MLX-8bit"
let choices = [small, large]
check(StartupModel.decide(saved: nil, onDisk: [], buildDefault: large, choices: choices) == .ask,
      "fresh install with no model asks")
check(StartupModel.decide(saved: nil, onDisk: [small], buildDefault: large, choices: choices) == .use(small, remember: true),
      "only the small model on disk: use it, no download of the default")
check(StartupModel.decide(saved: nil, onDisk: [large], buildDefault: large, choices: choices) == .use(large, remember: true),
      "only the default on disk: use it")
check(StartupModel.decide(saved: nil, onDisk: [small, large], buildDefault: large, choices: choices) == .use(large, remember: true),
      "both on disk: the build default")
check(StartupModel.decide(saved: nil, onDisk: [large, small], buildDefault: small, choices: choices) == .use(small, remember: true),
      "both on disk with a 0.6B default build: the build default")
check(StartupModel.decide(saved: small, onDisk: [large], buildDefault: large, choices: choices) == .use(small, remember: false),
      "a saved choice wins even if another model is on disk")
check(StartupModel.decide(saved: large, onDisk: [], buildDefault: large, choices: choices) == .use(large, remember: false),
      "a saved choice not on disk is kept (and downloaded)")
check(StartupModel.decide(saved: "Qwen3-ASR-9B", onDisk: [], buildDefault: large, choices: choices) == .ask,
      "an unknown saved name counts as no choice")
check(StartupModel.decide(saved: "Qwen3-ASR-9B", onDisk: [small], buildDefault: large, choices: choices) == .use(small, remember: true),
      "an unknown saved name is replaced by the model on disk")
check(StartupModel.decide(saved: nil, onDisk: ["Qwen3-ASR-9B"], buildDefault: large, choices: choices) == .ask,
      "a non-selectable model on disk does not count")

// Permission status line from the child process.
typealias Snapshot = PermissionRelaunch.Snapshot
typealias Abilities = PermissionRelaunch.Abilities
let mixed = Abilities(microphone: true, hotkey: false)
check(PermissionRelaunch.format(mixed) == "VIPermissions microphone=1 hotkey=0", "status line format")
check(PermissionRelaunch.parse(PermissionRelaunch.format(mixed)) == mixed, "status line round-trips")
check(PermissionRelaunch.parse(PermissionRelaunch.format(mixed) + "\n") == mixed, "trailing newline is fine")
check(PermissionRelaunch.parse("") == nil, "empty output is no answer")
check(PermissionRelaunch.parse("VIPermissions microphone=1") == nil, "a missing field is no answer")
check(PermissionRelaunch.parse("VIPermissions microphone=1 hotkey=2") == nil, "a bad value is no answer")
check(PermissionRelaunch.parse("VIPermissions hotkey=1 hotkey=1") == nil, "a repeated field is no answer")
check(PermissionRelaunch.parse("VIPermissions microphone=1 input=1 accessibility=1") == nil,
      "the old three-field line is no answer")
check(PermissionRelaunch.parse("noise\n" + PermissionRelaunch.format(mixed)) == nil, "extra lines are no answer")
check(PermissionRelaunch.parse("Other microphone=1 hotkey=1") == nil, "wrong prefix is no answer")

// Only Microphone and Accessibility: no Input Monitoring anywhere.
check(PermissionRelaunch.Permission.allCases == [.microphone, .accessibility], "two permissions")

// The hotkey tap is retried in this process for inProcessTapGrace after
// Accessibility is on before a child process is asked.
let failStart = Date(timeIntervalSinceReferenceDate: 2_000_000)
let grace = PermissionRelaunch.inProcessTapGrace
func stuck(accessibility: Bool = true, listening: Bool = false, since: Date? = failStart, after: TimeInterval) -> Bool {
    PermissionRelaunch.hotkeyStuck(accessibility: accessibility, listening: listening, tapFailingSince: since,
                                   now: failStart.addingTimeInterval(after))
}
check(grace == 3, "the tap is retried here for about 3 s first")
check(!stuck(after: 0), "first failure: retry here, not stuck yet")
check(!stuck(after: grace - 0.1), "just under the grace: not stuck yet")
check(stuck(after: grace), "failing for the grace with Accessibility on: stuck")
check(stuck(after: 120), "still failing later: stuck")
check(!stuck(listening: true, after: 120), "the tap runs: not stuck")
check(!stuck(accessibility: false, after: 120), "Accessibility off: not stuck (nothing to fix by relaunching)")
check(!stuck(since: nil, after: 120), "no failure recorded: not stuck")

// When to ask a fresh child process.
check(PermissionRelaunch.needsFreshCheck(microphone: false, hotkeyStuck: false), "microphone missing: ask a child process")
check(PermissionRelaunch.needsFreshCheck(microphone: true, hotkeyStuck: true), "hotkey stuck here: ask a child process")
check(!PermissionRelaunch.needsFreshCheck(microphone: true, hotkeyStuck: false),
      "microphone on, hotkey fine or Accessibility off: no child process")

// Stale grants: what a fresh process can use and this one cannot.
let freshAll = Abilities(microphone: true, hotkey: true)
let freshNone = Abilities(microphone: false, hotkey: false)
check(PermissionRelaunch.staleGrants(microphone: false, hotkeyStuck: false, fresh: Abilities(microphone: true, hotkey: false))
      == [.microphone], "microphone granted outside this process")
check(PermissionRelaunch.staleGrants(microphone: true, hotkeyStuck: true, fresh: freshAll) == [.accessibility],
      "hotkey stuck here, a fresh process can listen: relaunch for Accessibility")
check(PermissionRelaunch.staleGrants(microphone: true, hotkeyStuck: false, fresh: freshAll).isEmpty,
      "hotkey not stuck here (still within the grace, or running): no relaunch for it")
check(PermissionRelaunch.staleGrants(microphone: true, hotkeyStuck: true, fresh: freshNone).isEmpty,
      "a fresh process cannot listen either: a relaunch would not help")
check(PermissionRelaunch.staleGrants(microphone: true, hotkeyStuck: false, fresh: freshNone).isEmpty,
      "a permission revoked outside is not a reason to relaunch")
check(PermissionRelaunch.staleGrants(microphone: false, hotkeyStuck: true, fresh: freshAll) == [.microphone, .accessibility],
      "both")

// When a relaunch is allowed.
let idle = PermissionRelaunch.Conditions(staleGrants: [.accessibility], triedBefore: [], recording: false,
                                         transcriptionsPending: false, modalOpen: false)
check(PermissionRelaunch.shouldRelaunch(idle), "idle with a stale grant relaunches")
var blocked = idle
blocked.staleGrants = []
check(!PermissionRelaunch.shouldRelaunch(blocked), "no stale grant: no relaunch")
blocked = idle; blocked.recording = true
check(!PermissionRelaunch.shouldRelaunch(blocked), "never while recording or dictating")
blocked = idle; blocked.transcriptionsPending = true
check(!PermissionRelaunch.shouldRelaunch(blocked), "never with a transcription outstanding")
blocked = idle; blocked.modalOpen = true
check(!PermissionRelaunch.shouldRelaunch(blocked), "never under an alert")
blocked = idle; blocked.triedBefore = [.accessibility]
check(!PermissionRelaunch.shouldRelaunch(blocked), "a relaunch already tried for the same grant does not loop")
var later = idle
later.staleGrants = [.accessibility, .microphone]
later.triedBefore = [.accessibility]
check(PermissionRelaunch.shouldRelaunch(later), "a newly granted permission after a relaunch relaunches again")
var micGrant = idle
micGrant.staleGrants = [.microphone]
check(PermissionRelaunch.shouldRelaunch(micGrant), "a stale microphone grant relaunches")

// What a relaunch was for works in the new instance.
let bothOn = Snapshot(microphone: true, accessibility: true)
check(PermissionRelaunch.relaunchWorked(.accessibility, bothOn, hotkeyListening: true), "Accessibility on and hotkey running")
check(!PermissionRelaunch.relaunchWorked(.accessibility, bothOn, hotkeyListening: false),
      "Accessibility on but the hotkey still fails: not worked")
check(!PermissionRelaunch.relaunchWorked(.accessibility, Snapshot(microphone: true, accessibility: false), hotkeyListening: true),
      "hotkey from Input Monitoring but Accessibility off: not worked")
check(PermissionRelaunch.relaunchWorked(.microphone, Snapshot(microphone: true, accessibility: false), hotkeyListening: false),
      "microphone on")
check(!PermissionRelaunch.relaunchWorked(.microphone, Snapshot(microphone: false, accessibility: true), hotkeyListening: true),
      "microphone still off")

// Relaunch arguments round-trip.
let relaunchArgs = PermissionRelaunch.relaunchArguments(pid: 4321, tried: [.microphone, .accessibility], hideDownloadWindow: true)
check(relaunchArgs == ["--vi-wait-for-pid", "4321", "--vi-permission-relaunch", "accessibility,microphone",
                       "--vi-download-window-hidden"], "relaunch arguments")
check(PermissionRelaunch.waitPID(in: ["/app"] + relaunchArgs) == 4321, "wait pid parses back")
check(PermissionRelaunch.triedBefore(in: ["/app"] + relaunchArgs) == [.microphone, .accessibility], "tried set parses back")
let manualArgs = PermissionRelaunch.relaunchArguments(pid: 7, tried: [], hideDownloadWindow: false)
check(manualArgs == ["--vi-wait-for-pid", "7"], "a plain restart only waits")
check(PermissionRelaunch.triedBefore(in: manualArgs).isEmpty, "a plain restart tried nothing")
check(PermissionRelaunch.waitPID(in: ["/app"]) == nil, "a normal launch waits for nobody")
check(PermissionRelaunch.waitPID(in: ["/app", "--vi-wait-for-pid"]) == nil, "missing pid")
check(PermissionRelaunch.waitPID(in: ["/app", "--vi-wait-for-pid", "x"]) == nil, "non-numeric pid")
check(PermissionRelaunch.waitPID(in: ["/app", "--vi-wait-for-pid", "0"]) == nil, "pid 0")
check(PermissionRelaunch.triedBefore(in: ["/app", "--vi-permission-relaunch", "accessibility,bogus"]) == [.accessibility],
      "unknown permission names are ignored")
check(PermissionRelaunch.triedBefore(in: ["/app", "--vi-permission-relaunch", "input"]).isEmpty,
      "the old input reason from an earlier version is ignored")

// A download running in the background goes on in the relaunched instance.
let backgroundArgs = PermissionRelaunch.relaunchArguments(pid: 9, tried: [.accessibility], hideDownloadWindow: false,
                                                          backgroundDownload: large)
check(backgroundArgs == ["--vi-wait-for-pid", "9", "--vi-permission-relaunch", "accessibility",
                         "--vi-background-download", large], "background download argument")
check(PermissionRelaunch.backgroundDownload(in: ["/app"] + backgroundArgs, choices: choices) == large,
      "background download model parses back")
check(PermissionRelaunch.waitPID(in: ["/app"] + backgroundArgs) == 9, "wait pid still parses next to it")
check(PermissionRelaunch.backgroundDownload(in: ["/app"] + relaunchArgs, choices: choices) == nil,
      "no background download argument: nothing to resume")
check(PermissionRelaunch.backgroundDownload(in: ["/app", "--vi-background-download"], choices: choices) == nil,
      "missing model name")
check(PermissionRelaunch.backgroundDownload(in: ["/app", "--vi-background-download", "Qwen3-ASR-9B"], choices: choices) == nil,
      "an unknown model is not downloaded")

// Switching models while a download runs.
check(ModelSwitch.action(target: small, targetOnDisk: true, downloading: nil) == .load,
      "no download running: just load")
check(ModelSwitch.action(target: small, targetOnDisk: false, downloading: nil) == .load,
      "no download running, target missing: load (which downloads it)")
check(ModelSwitch.action(target: small, targetOnDisk: true, downloading: large) == .loadKeepingDownload,
      "back to a downloaded model: switch now, the download goes on")
check(ModelSwitch.action(target: small, targetOnDisk: false, downloading: large) == .cancelDownloadThenLoad,
      "to another model that needs a download: stop the running one first")
check(ModelSwitch.action(target: large, targetOnDisk: false, downloading: large) == .followDownload,
      "to the model being downloaded: keep its download")
check(ModelSwitch.action(target: large, targetOnDisk: true, downloading: large) == .followDownload,
      "to the model being downloaded, whatever the disk says: keep its download")

// When that download ends.
check(ModelSwitch.finish(model: large, selected: small, switchWaiting: false) == .keepInBackground,
      "a background download does not take over the user's choice")
check(ModelSwitch.finish(model: large, selected: large, switchWaiting: false) == .useDownloaded,
      "the selected model's download is used")
check(ModelSwitch.finish(model: large, selected: small, switchWaiting: true) == .loadSelected,
      "a switch waiting for the stop loads the selected model")
check(ModelSwitch.finish(model: large, selected: large, switchWaiting: true) == .loadSelected,
      "a waiting switch wins even if it came back to the same model")

// The menu line of a download for a model that is not the selected one.
typealias Line = BackgroundDownload.Line
check(BackgroundDownload.line(model: nil, selected: small, running: false, stopping: false, stopped: nil) == .hidden,
      "no download yet: no line")
check(BackgroundDownload.line(model: large, selected: small, running: true, stopping: false, stopped: nil) == .downloading,
      "background download running: progress line")
check(BackgroundDownload.line(model: large, selected: large, running: true, stopping: false, stopped: nil) == .hidden,
      "the selected model's download uses the first menu line instead")
check(BackgroundDownload.line(model: large, selected: small, running: true, stopping: true, stopped: nil) == .hidden,
      "a download told to stop shows no progress line")
check(BackgroundDownload.line(model: large, selected: small, running: false, stopping: false, stopped: .paused) == .paused,
      "a cancelled background download keeps a line to resume it")
check(BackgroundDownload.line(model: large, selected: small, running: false, stopping: false, stopped: .failed) == .failed,
      "a failed background download keeps a line to reopen its window")
check(BackgroundDownload.line(model: large, selected: small, running: false, stopping: false, stopped: nil) == .hidden,
      "a finished background download leaves no line")
check(BackgroundDownload.line(model: large, selected: large, running: false, stopping: false, stopped: .paused) == .hidden,
      "once its model is selected the first menu line takes over")
check(BackgroundDownload.line(model: large, selected: small, running: true, stopping: false, stopped: .failed) == .downloading,
      "running again: the progress line, whatever ended before")

// Permissions window: both permissions are required. It opens at launch
// while either is missing, or to confirm a permission relaunch; says "ready"
// (and closes itself) exactly when both are on.
let allOn = Snapshot(microphone: true, accessibility: true)
let noMic = Snapshot(microphone: false, accessibility: true)
let noAX = Snapshot(microphone: true, accessibility: false)
let noRequired = Snapshot(microphone: false, accessibility: false)
var everySnapshot: [Snapshot] = []
for microphone in [false, true] {
    for accessibility in [false, true] {
        everySnapshot.append(Snapshot(microphone: microphone, accessibility: accessibility))
    }
}
check(PermissionGuide.atLaunch(noMic, relaunchedForPermissions: false) == .show, "missing Microphone opens it")
check(PermissionGuide.atLaunch(noAX, relaunchedForPermissions: false) == .show, "missing Accessibility opens it")
check(PermissionGuide.atLaunch(noAX, relaunchedForPermissions: true) == .show,
      "after a relaunch, Accessibility still missing: the checklist, not all set")
check(PermissionGuide.atLaunch(allOn, relaunchedForPermissions: false) == .none, "nothing missing: no window")
check(PermissionGuide.atLaunch(allOn, relaunchedForPermissions: true) == .showAllSet,
      "a permission relaunch with everything on shows all set")
for snapshot in everySnapshot where snapshot != allOn {
    for relaunched in [false, true] {
        check(PermissionGuide.atLaunch(snapshot, relaunchedForPermissions: relaunched) == .show,
              "any permission missing opens the window at launch (\(snapshot))")
    }
}
check(PermissionGuide.requiredGranted(allOn), "both on: granted")
check(!PermissionGuide.requiredGranted(noAX), "Accessibility missing: not granted")
check(!PermissionGuide.requiredGranted(noMic), "Microphone missing: not granted")
check(PermissionGuide.microphoneButton(.notAsked, requestPending: false) == .request, "never asked: the system prompt")
check(PermissionGuide.microphoneButton(.notAsked, requestPending: true) == .none, "prompt already up: nothing")
check(PermissionGuide.microphoneButton(.denied, requestPending: false) == .openSettings, "denied: System Settings")
check(PermissionGuide.microphoneButton(.granted, requestPending: false) == .openSettings, "granted: System Settings")

// What the window shows: "ready" only with both on, the checklist otherwise.
check(PermissionGuide.page(allOn) == .done, "everything on: ready")
check(PermissionGuide.page(noAX) == .checklist, "Accessibility missing: the checklist, not ready")
check(PermissionGuide.page(noMic) == .checklist, "Microphone missing: the checklist")
for snapshot in everySnapshot {
    check((PermissionGuide.page(snapshot) == .done) == (snapshot == allOn),
          "ready exactly when both are on (\(snapshot))")
}

// The "ready" page closes itself 5 s after it shows; the pointer over the
// window pauses that, and after it leaves the page closes 2 s later.
typealias DoneClose = PermissionGuide.DoneClose
check(DoneClose.delay(hovering: false, hoveredBefore: false) == 5, "not hovered: closes after about 5 s")
check(DoneClose.delay(hovering: true, hoveredBefore: false) == nil, "pointer over the window: paused")
check(DoneClose.delay(hovering: true, hoveredBefore: true) == nil, "still over the window: paused")
check(DoneClose.delay(hovering: false, hoveredBefore: true) == 2, "pointer left: closes 2 s later")
check(DoneClose.firstDelay > DoneClose.afterHoverDelay, "the first wait is the longer one")

// Progress: how many of the two permissions are on.
check(PermissionGuide.requiredCount == 2, "two required permissions")
check(PermissionGuide.requiredProgress(noRequired) == 0, "none on: 0")
check(PermissionGuide.requiredProgress(noAX) == 1, "Microphone only: 1")
check(PermissionGuide.requiredProgress(noMic) == 1, "Accessibility only counts too: 1")
check(PermissionGuide.requiredProgress(allOn) == 2, "both on: 2")
check(PermissionGuide.progressFraction(noRequired) == 0, "none on: empty bar")
check(PermissionGuide.progressFraction(noAX) == 0.5, "one on: half bar")
check(PermissionGuide.progressFraction(allOn) == 1, "ready page: full bar")
// The "ready" page is the same page with every card green and a full bar.
for permission in PermissionRelaunch.Permission.allCases {
    check(PermissionGuide.rowStyle(permission, allOn) == .granted, "ready page: \(permission) card shows On")
}

// Which card style each row gets: every missing one is coral.
check(PermissionGuide.rowStyle(.microphone, noMic) == .requiredMissing, "Microphone missing: coral")
check(PermissionGuide.rowStyle(.accessibility, noAX) == .requiredMissing, "Accessibility missing: coral")
check(PermissionGuide.rowStyle(.microphone, noAX) == .granted, "Microphone on: green")
check(PermissionGuide.rowStyle(.accessibility, noMic) == .granted, "Accessibility on: green")
for permission in PermissionRelaunch.Permission.allCases {
    check(PermissionGuide.rowStyle(permission, noRequired) == .requiredMissing,
          "all missing: every card coral (\(permission))")
}

// System permission prompts only come from a click: never at launch, never
// from the periodic check, whatever is missing.
for trigger in [PermissionGuide.Trigger.launch, .statusCheck] {
    for permission in PermissionRelaunch.Permission.allCases {
        for mic in [PermissionGuide.MicrophoneStatus.notAsked, .denied, .granted] {
            for pending in [false, true] {
                for prompted in [nil, Date(timeIntervalSinceReferenceDate: 0)] as [Date?] {
                    check(PermissionGuide.requestAction(permission, trigger: trigger, microphone: mic,
                                                        microphoneRequestPending: pending,
                                                        accessibilityPromptedAt: prompted,
                                                        now: Date(timeIntervalSinceReferenceDate: 100)) == .nothing,
                          "no system request without a click (\(permission))")
                }
            }
        }
    }
}
let promptTime = Date(timeIntervalSinceReferenceDate: 2_000_000)
func click(_ permission: PermissionRelaunch.Permission, mic: PermissionGuide.MicrophoneStatus = .notAsked,
           pending: Bool = false, prompted: Date? = nil,
           at now: Date = promptTime) -> PermissionGuide.RequestAction {
    PermissionGuide.requestAction(permission, trigger: .userClick, microphone: mic, microphoneRequestPending: pending,
                                  accessibilityPromptedAt: prompted, now: now)
}
check(click(.microphone, mic: .notAsked) == .microphonePrompt,
      "Microphone never asked: the system prompt only, no System Settings")
check(click(.microphone, mic: .notAsked, pending: true) == .nothing, "Microphone prompt already up: nothing")
check(click(.microphone, mic: .denied) == .openSettings, "Microphone denied: System Settings")
check(click(.microphone, mic: .notAsked, prompted: promptTime, at: promptTime.addingTimeInterval(60))
      == .microphonePrompt, "an earlier Accessibility request does not change the Microphone click")
// Accessibility: the first click makes the system request only (its prompt
// opens System Settings itself), whatever the microphone is doing. A
// later click 3 s or more after that request (the permission still off)
// opens System Settings: the prompt does not come up again once denied.
// Sooner, nothing (the prompt may still be up).
check(PermissionGuide.accessibilityPromptWait == 3, "a second click opens System Settings 3 s after the request")
for mic in [PermissionGuide.MicrophoneStatus.notAsked, .denied, .granted] {
    for pending in [false, true] {
        check(click(.accessibility, mic: mic, pending: pending) == .accessibilityPrompt,
              "Accessibility first click: the system request only, no System Settings")
        check(click(.accessibility, mic: mic, pending: pending, prompted: promptTime,
                    at: promptTime.addingTimeInterval(PermissionGuide.accessibilityPromptWait)) == .openSettings,
              "Accessibility clicked again 3 s after the request: System Settings")
    }
}
check(click(.accessibility, prompted: promptTime, at: promptTime) == .nothing,
      "Accessibility clicked again at once: nothing (no second prompt, no System Settings)")
check(click(.accessibility, prompted: promptTime, at: promptTime.addingTimeInterval(2.9)) == .nothing,
      "Accessibility clicked again 2.9 s after the request: nothing yet")
check(click(.accessibility, prompted: promptTime, at: promptTime.addingTimeInterval(600)) == .openSettings,
      "Accessibility clicked again 10 minutes later: System Settings")

// The Permissions window comes to the front only at the check where a
// permission goes from off to on.
let axOnly = PermissionRelaunch.Snapshot(microphone: false, accessibility: true)
func gained(_ before: PermissionRelaunch.Snapshot?, _ after: PermissionRelaunch.Snapshot) -> Bool {
    PermissionGuide.gainedPermission(before: before, after: after)
}
check(gained(noAX, allOn), "Accessibility turned on: to the front")
check(gained(axOnly, allOn), "Microphone turned on: to the front")
check(gained(noRequired, noAX), "one of two turned on: to the front")
check(gained(noRequired, axOnly), "Accessibility alone turned on: to the front")
check(gained(noRequired, allOn), "both turned on at once: to the front")
for snapshot in [noRequired, noAX, axOnly, allOn] {
    check(!gained(snapshot, snapshot), "no change since the last check: stays where it is")
    check(!gained(nil, snapshot), "first check (launch decides): not from here")
}
check(!gained(allOn, noAX), "a permission turned off: not to the front")
check(gained(noAX, axOnly), "Accessibility on while Microphone went off: to the front")

// A permission relaunch starts the new instance in front (it opens the
// Permissions window); a plain restart does not take the focus.
check(PermissionRelaunch.activatesNewInstance(tried: [.accessibility]), "permission relaunch: new instance in front")
check(PermissionRelaunch.activatesNewInstance(tried: [.microphone, .accessibility]),
      "relaunch for both: new instance in front")
check(!PermissionRelaunch.activatesNewInstance(tried: []), "plain restart: stays in the background")

// "Can't find VoiceInput in the list? Drag this icon …": only from
// PermissionGuide.addHintDelay (3 s) after a Turn On click on
// Accessibility, and only while it is still off.
let clickTime = Date(timeIntervalSinceReferenceDate: 1_000_000)
let afterDelay = clickTime.addingTimeInterval(PermissionGuide.addHintDelay)
func hint(_ permission: PermissionRelaunch.Permission, _ clicked: [PermissionRelaunch.Permission: Date],
          at now: Date, _ snapshot: PermissionRelaunch.Snapshot) -> Bool {
    PermissionGuide.showsAddHint(permission, clickedAt: clicked, now: now, snapshot)
}
check(PermissionGuide.addHintDelay == 3, "the hint waits about 3 s after the click")
check(!hint(.accessibility, [:], at: afterDelay, noRequired), "no click yet: no hint")
check(!hint(.accessibility, [.accessibility: clickTime], at: clickTime, noAX), "Accessibility just clicked: no hint yet")
check(!hint(.accessibility, [.accessibility: clickTime], at: clickTime.addingTimeInterval(2.9), noAX),
      "Accessibility clicked 2.9 s ago: no hint yet")
check(hint(.accessibility, [.accessibility: clickTime], at: afterDelay, noAX),
      "Accessibility clicked 3 s ago and off: hint")
check(hint(.accessibility, [.accessibility: clickTime], at: clickTime.addingTimeInterval(60), noAX),
      "Accessibility still off a minute later: hint stays")
check(!hint(.accessibility, [.accessibility: clickTime], at: afterDelay, allOn), "Accessibility turned on: hint gone")
check(!hint(.accessibility, [.microphone: clickTime], at: afterDelay, noRequired),
      "a click on Microphone does not add the hint to Accessibility")
check(!hint(.microphone, [.microphone: clickTime, .accessibility: clickTime], at: afterDelay, noRequired),
      "Microphone never gets the hint (it is asked in a prompt)")

// The menu's permission lines are rebuilt only when their state changes.
let menuA = PermissionGuide.MenuState(missing: [.accessibility], restart: false)
check(menuA == PermissionGuide.MenuState(missing: [.accessibility], restart: false), "same lines: no rebuild")
check(menuA != PermissionGuide.MenuState(missing: [], restart: false), "Accessibility turned on: rebuild")
check(menuA != PermissionGuide.MenuState(missing: [.accessibility], restart: true), "restart line added: rebuild")
check(menuA != PermissionGuide.MenuState(missing: [.microphone, .accessibility], restart: false), "another one missing: rebuild")

// Both windows open: Permissions above, download below, no overlap, centered.
let screen = CGRect(origin: CGPoint(x: 0, y: 25), size: CGSize(width: 1440, height: 875))
let permissionSize = CGSize(width: 500, height: 330)
let downloadSize = CGSize(width: 420, height: 160)
let stacked = PermissionGuide.stackedOrigins(visible: screen, top: permissionSize, bottom: downloadSize)
check(stacked.top.y >= stacked.bottom.y + downloadSize.height + 8, "the Permissions window sits above, with a gap")
let screenTop: CGFloat = screen.origin.y + screen.size.height
let screenMidX: CGFloat = screen.origin.x + screen.size.width / 2
let screenMidY: CGFloat = screen.origin.y + screen.size.height / 2
check(stacked.top.y + permissionSize.height <= screenTop && stacked.bottom.y >= screen.origin.y, "both on screen")
let topMidX: CGFloat = stacked.top.x + permissionSize.width / 2
let bottomMidX: CGFloat = stacked.bottom.x + downloadSize.width / 2
check(abs(topMidX - screenMidX) < 1 && abs(bottomMidX - screenMidX) < 1, "both centered horizontally")
let middle: CGFloat = (stacked.bottom.y + stacked.top.y + permissionSize.height) / 2
check(abs(middle - screenMidY) < 1, "the pair is centered vertically")
let tiny = CGRect(origin: CGPoint(x: 0, y: 0), size: CGSize(width: 400, height: 400))
let squeezed = PermissionGuide.stackedOrigins(visible: tiny, top: permissionSize, bottom: downloadSize)
let tinyLeft: CGFloat = tiny.origin.x
check(squeezed.bottom.y == tiny.origin.y, "too small a screen: the download window keeps the bottom edge")
check(squeezed.bottom.x >= tinyLeft && squeezed.top.x >= tinyLeft, "too small a screen: nothing goes off the left")

// The start cue of a Right ⌘ press waits cueDelay (the app uses 0.15 s),
// shorter than tapMax (0.35 s), which still alone decides tap vs push-to-talk.
let tapMax = 0.35
let cueDelay = 0.15
check(StartCue.delay(cueDelay: cueDelay) == cueDelay, "the cue waits cueDelay, not tapMax")
check(StartCue.isTap(heldFor: 0.1, tapMax: tapMax), "0.1 s: a tap")
check(StartCue.isTap(heldFor: 0.2, tapMax: tapMax), "0.2 s (past cueDelay): still a tap")
check(StartCue.isTap(heldFor: 0.349, tapMax: tapMax), "just under tapMax: a tap")
check(!StartCue.isTap(heldFor: 0.35, tapMax: tapMax), "tapMax: push-to-talk")
check(!StartCue.isTap(heldFor: 2, tapMax: tapMax), "2 s: push-to-talk")
check(StartCue.plays(stillHeld: true, heldFor: 0.15, cueDelay: cueDelay), "still held when the delay ends: start cue")
check(StartCue.plays(stillHeld: true, heldFor: 0.6, cueDelay: cueDelay), "still held, timer late: start cue")
check(!StartCue.plays(stillHeld: false, heldFor: 0.15, cueDelay: cueDelay),
      "released before the delay ended (a quick tap, or the first press of a double-tap): no start cue")
check(!StartCue.plays(stillHeld: true, heldFor: 0.1, cueDelay: cueDelay), "never before cueDelay")
for hold in stride(from: 0.0, through: 1.0, by: 0.05) {
    // Every push-to-talk (not a tap) has passed cueDelay, so it gets the cue.
    if !StartCue.isTap(heldFor: hold, tapMax: tapMax) {
        check(StartCue.plays(stillHeld: true, heldFor: hold, cueDelay: cueDelay),
              "push-to-talk always plays the start cue (\(hold) s)")
    }
}

// The engine may start slowly: the cue waits only what is left of cueDelay
// after the press, never a negative time.
check(StartCue.delay(cueDelay: cueDelay, elapsed: 0) == cueDelay, "fast engine start: the cue waits cueDelay")
check(abs(StartCue.delay(cueDelay: cueDelay, elapsed: 0.1) - 0.05) < 1e-9, "engine took 0.1 s: the cue waits the other 0.05 s")
check(StartCue.delay(cueDelay: cueDelay, elapsed: 0.15) == 0, "engine took cueDelay: the cue is due now")
check(StartCue.delay(cueDelay: cueDelay, elapsed: 1.2) == 0, "engine took longer than cueDelay: due now, not negative")

// Right ⌘ push-to-talk follows Right ⌘'s own device bit (0x10), not the
// Command flag that either ⌘ sets. Raw flags as macOS sends them:
// Command 0x100000, Left ⌘ device bit 0x08, Right ⌘ 0x10, plus 0x100.
let rightCmd: Int64 = 54, leftCmd: Int64 = 55, shiftKey: Int64 = 56
let cmdFlag: UInt64 = 0x100000, leftBit: UInt64 = 0x08, rightBit: UInt64 = 0x10, base: UInt64 = 0x100
/// Feeds flagsChanged events through RightCommandHotkey.edge as Hotkey does
/// and returns the edges seen and whether Right ⌘ is still held at the end.
func runHotkey(_ events: [(Int64, UInt64)]) -> (edges: [RightCommandHotkey.Edge], held: Bool) {
    var held = false
    var edges: [RightCommandHotkey.Edge] = []
    for (keycode, flags) in events {
        if let edge = RightCommandHotkey.edge(keycode: keycode, flags: flags, held: held) {
            edges.append(edge)
            held = edge == .press
        }
    }
    return (edges, held)
}
check(RightCommandHotkey.keycode == 54 && RightCommandHotkey.deviceMask == 0x10, "Right ⌘ keycode and device bit")
check(RightCommandHotkey.isDown(flags: base | cmdFlag | rightBit), "Right ⌘ bit set: down")
check(!RightCommandHotkey.isDown(flags: base | cmdFlag | leftBit), "only Left ⌘ down: Right ⌘ is up although Command is on")
check(!RightCommandHotkey.isDown(flags: base), "nothing down")
let onlyRight = runHotkey([(rightCmd, base | cmdFlag | rightBit), (rightCmd, base)])
check(onlyRight.edges == [.press, .release] && !onlyRight.held, "Right ⌘ alone: press, then release")
let leftHeldRightReleasedFirst = runHotkey([
    (rightCmd, base | cmdFlag | rightBit),            // Right ⌘ down
    (leftCmd, base | cmdFlag | rightBit | leftBit),   // Left ⌘ down too
    (rightCmd, base | cmdFlag | leftBit),             // Right ⌘ up, Left still down
])
check(leftHeldRightReleasedFirst.edges == [.press, .release] && !leftHeldRightReleasedFirst.held,
      "Right ⌘ then Left ⌘, Right released first: the release is seen while Command stays on")
let leftReleasedFirst = runHotkey([
    (rightCmd, base | cmdFlag | rightBit),
    (leftCmd, base | cmdFlag | rightBit | leftBit),
    (leftCmd, base | cmdFlag | rightBit),             // Left ⌘ up: Right still held
])
check(leftReleasedFirst.edges == [.press] && leftReleasedFirst.held, "Left ⌘ released first: Right ⌘ still held")
let leftThenRight = runHotkey([
    (leftCmd, base | cmdFlag | leftBit),              // Left ⌘ down first
    (rightCmd, base | cmdFlag | leftBit | rightBit),  // Right ⌘ down
    (rightCmd, base | cmdFlag | leftBit),             // Right ⌘ up, Left still down
    (leftCmd, base),                                  // Left ⌘ up
])
check(leftThenRight.edges == [.press, .release] && !leftThenRight.held,
      "Left ⌘ held, Right ⌘ pressed and released: one press, one release")
let leftThenRightLeftUpFirst = runHotkey([
    (leftCmd, base | cmdFlag | leftBit),
    (rightCmd, base | cmdFlag | leftBit | rightBit),
    (leftCmd, base | cmdFlag | rightBit),             // Left ⌘ up first
    (rightCmd, base),                                 // then Right ⌘ up
])
check(leftThenRightLeftUpFirst.edges == [.press, .release] && !leftThenRightLeftUpFirst.held,
      "Left ⌘ held, Right ⌘ pressed, Left released first: release comes with Right ⌘'s own release")
check(runHotkey([(leftCmd, base | cmdFlag | leftBit), (leftCmd, base)]).edges.isEmpty, "Left ⌘ alone: nothing")
check(runHotkey([(shiftKey, base | 0x20000 | 0x02), (rightCmd, base | 0x20000 | 0x02 | cmdFlag | rightBit),
                 (shiftKey, base | cmdFlag | rightBit), (rightCmd, base)]).edges == [.press, .release],
      "Shift around a Right ⌘ press: Shift's events change nothing")
check(RightCommandHotkey.edge(keycode: shiftKey, flags: base | 0x20000 | 0x02 | cmdFlag | rightBit, held: false) == nil
      && RightCommandHotkey.edge(keycode: leftCmd, flags: base | cmdFlag | leftBit, held: true) == nil,
      "only Right ⌘'s own events press or release (Right ⌘ already down when the tap started, then Shift: no press)")
check(RightCommandHotkey.edge(keycode: rightCmd, flags: base | cmdFlag | rightBit, held: true) == nil,
      "a repeated down while held: no second press")
check(RightCommandHotkey.edge(keycode: rightCmd, flags: base | cmdFlag | leftBit, held: false) == nil,
      "an up while not held: no release")

// Interface Language: "zh"/"en" override the system language; a missing or
// unknown setting follows the first preferred language.
check(L10n.resolveChinese(setting: nil, preferredLanguages: ["zh-Hans-CN", "en-US"]),
      "no setting, Chinese system: Chinese")
check(!L10n.resolveChinese(setting: nil, preferredLanguages: ["en-US", "zh-Hans-CN"]),
      "no setting, English system: English")
check(!L10n.resolveChinese(setting: nil, preferredLanguages: []), "no setting, no languages: English")
check(L10n.resolveChinese(setting: "zh", preferredLanguages: ["en-US"]), "zh on an English system: Chinese")
check(!L10n.resolveChinese(setting: "en", preferredLanguages: ["zh-Hans-CN"]), "en on a Chinese system: English")
check(L10n.resolveChinese(setting: "system", preferredLanguages: ["zh-Hans-CN"]), "system follows Chinese")
check(!L10n.resolveChinese(setting: "system", preferredLanguages: ["en-SE"]), "system follows English")
check(L10n.resolveChinese(setting: "fr", preferredLanguages: ["zh-Hans-CN"]), "unknown value, Chinese system: Chinese")
check(!L10n.resolveChinese(setting: "fr", preferredLanguages: ["en-US"]), "unknown value, English system: English")
check(L10n.resolveChinese(setting: nil, preferredLanguages: ["zh-Hant-HK"]), "zh-Hant-HK system: Chinese")
check(L10n.resolveChinese(setting: "system", preferredLanguages: ["ZH-HANT-TW"]), "system language case does not matter")
check(L10n.interfaceLanguageKey == "VIInterfaceLanguage", "defaults key")
check(L10n.interfaceLanguageChoices == ["system", "zh", "en"], "menu choices in order")

// Mic start (MicStart): engine work runs on a serial audio queue; a start
// CoreAudio does not answer in time must fail the press and not freeze or
// leave a recording state; its late answer brings the recorder back.
do {
    // Fast path: start, answer, reuse while hot, stop.
    var mic = MicStart()
    check(mic.phase == .idle && !mic.engineMayRun && !mic.isWedged, "mic starts idle")
    check(mic.requestStart() == .dispatch(token: 1), "a press dispatches a start")
    check(mic.engineMayRun && !mic.isRunning, "a pending start may run but does not capture yet")
    check(mic.answered(token: 1, ok: true) == .started, "its answer starts the press")
    check(mic.isRunning, "running after the answer")
    check(mic.requestStart() == .alreadyRunning, "a press within the double-tap window reuses the hot engine")
    check(mic.requestStop() == true && mic.phase == .idle, "a stop tears the running engine down")
    check(mic.requestStop() == false, "a second stop queues nothing")
    check(mic.requestStart() == .dispatch(token: 2), "the next press starts a new engine")
    check(mic.answered(token: 2, ok: false) == .failed && mic.phase == .idle, "a failed start fails the press")
    check(mic.timedOut(token: 2, keyDown: true) == .ignore && mic.phase == .idle, "a timeout after the answer changes nothing")
}
do {
    // Timeout while the press waits, presses fail fast, the late answer recovers.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.timedOut(token: 1, keyDown: true) == .notResponding(.heldPress), "a stuck start fails the waiting press")
    check(mic.isWedged && !mic.engineMayRun, "wedged after the timeout, nothing captures")
    check(mic.requestStart() == .failFast, "a new press while stuck fails at once")
    check(mic.isWedged, "a fail-fast press queues nothing")
    check(mic.requestStop() == false, "no teardown queued behind the stuck start")
    check(mic.timedOut(token: 1, keyDown: true) == .ignore, "the timeout is reported once")
    check(mic.answered(token: 1, ok: true) == .recovered(tearDown: true),
          "a late successful start is torn down, not taken as started")
    check(mic.phase == .idle && !mic.isRunning, "back to idle after the late answer")
    check(mic.requestStart() == .dispatch(token: 2), "presses start the engine again after recovery")
    check(mic.answered(token: 2, ok: true) == .started, "and it captures")
}
do {
    // A late failure after the timeout: nothing to tear down.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.timedOut(token: 1, keyDown: true)
    check(mic.answered(token: 1, ok: false) == .recovered(tearDown: false), "late failure: recovered, no teardown")
    check(mic.phase == .idle, "idle after a late failure")
}
do {
    // Release before the async start answers: the teardown is queued behind it.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.requestStop() == true, "a release while starting queues the teardown")
    check(mic.phase == .starting(token: 1, wanted: false), "the start is no longer wanted")
    check(mic.answered(token: 1, ok: true) == .ignore, "its late answer starts nothing")
    check(mic.phase == .idle && !mic.engineMayRun, "idle after the unwanted start answers")
}
do {
    // Unwanted start that never answers: the message shows, no press fails.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.requestStop()
    check(mic.timedOut(token: 1, keyDown: false) == .notResponding(.nobody), "stuck after the release: message only")
    check(mic.requestStart() == .failFast, "and the next press fails fast")
}
do {
    // A tap, then a press (or a lock entry) while its start is pending.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.requestStart() == .join, "the second press takes over the pending start")
    check(mic.phase == .starting(token: 1, wanted: true), "joining dispatches nothing")
    check(mic.answered(token: 1, ok: true) == .started, "the joined start answers the second press")
    var failing = MicStart()
    _ = failing.requestStart()
    _ = failing.requestStart()
    check(failing.answered(token: 1, ok: false) == .failed && failing.phase == .idle,
          "a lock entry on a failing start fails, no locked state")
    var stuck = MicStart()
    _ = stuck.requestStart()
    _ = stuck.requestStart()
    check(stuck.timedOut(token: 1, keyDown: true) == .notResponding(.heldPress), "a stuck joined start fails the lock entry")
}
do {
    // Double-tap window ran out (stop) during the start, then a new press:
    // a new start behind the queued teardown, with its own watchdog.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.requestStop()
    check(mic.requestStart() == .dispatch(token: 2), "a press after the stop starts anew behind the teardown")
    check(mic.answered(token: 1, ok: true) == .ignore, "the old start's answer is ignored")
    check(mic.timedOut(token: 1, keyDown: true) == .ignore, "the old start's watchdog is ignored")
    check(mic.phase == .starting(token: 2, wanted: true), "the new start is still pending")
    check(mic.answered(token: 2, ok: true) == .started, "the new start answers the press")
    // The old start stuck: the new one times out behind it.
    var stuck = MicStart()
    _ = stuck.requestStart()
    _ = stuck.requestStop()
    _ = stuck.requestStart()
    check(stuck.timedOut(token: 2, keyDown: true) == .notResponding(.heldPress), "the newest start's backstop fails the press it never began for")
    check(stuck.answered(token: 1, ok: true) == .ignore && stuck.isWedged, "the older answer does not end the wedge")
    check(stuck.answered(token: 2, ok: true) == .recovered(tearDown: true), "the newest answer recovers")
}
do {
    var mic = MicStart()
    check(mic.answered(token: 7, ok: true) == .ignore && mic.phase == .idle, "a stray answer starts nothing")
    check(mic.timedOut(token: 7, keyDown: true) == .ignore && !mic.isWedged, "a stray timeout wedges nothing")
}

do {
    // A tap released while its start is pending keeps the engine wanted for
    // the double-tap window. If the start sticks then, no key is down: the
    // window ends without the error sound.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.phase == .starting(token: 1, wanted: true), "a released tap still wants its pending start")
    check(mic.timedOut(token: 1, keyDown: false) == .notResponding(.releasedTap),
          "stuck after a released tap: no error sound, the double-tap window ends")
    check(mic.isWedged && mic.requestStart() == .failFast, "and the next press fails fast")
    var held = MicStart()
    _ = held.requestStart()
    check(held.timedOut(token: 1, keyDown: true) == .notResponding(.heldPress), "stuck while the key is down: the press fails with the sound")
    var stopped = MicStart()
    _ = stopped.requestStart()
    _ = stopped.requestStop()
    check(stopped.timedOut(token: 1, keyDown: true) == .notResponding(.nobody), "a start nobody wants fails no press")
}
do {
    // The watchdog is armed when the start begins on the audio queue; until
    // then only the dispatch-time backstop runs.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.began(token: 1), "the current start's begin arms its watchdog")
    _ = mic.requestStop()
    check(mic.began(token: 1), "a stopped start still gets a watchdog (the message if it sticks)")
    check(mic.requestStart() == .dispatch(token: 2), "a press after the stop dispatches behind it")
    check(!mic.began(token: 1), "the older start's begin arms nothing")
    check(mic.began(token: 2), "the newer start's begin arms its watchdog")
    check(mic.answered(token: 2, ok: true) == .started && !mic.began(token: 2), "a begin after the answer arms nothing")
    // Behind a stuck job the start never begins: the backstop fails the press.
    var behind = MicStart()
    _ = behind.requestStart()
    _ = behind.requestStop()
    _ = behind.requestStart()
    check(behind.timedOut(token: 2, keyDown: true) == .notResponding(.heldPress), "never began: the backstop fails the waiting press")
    check(!behind.began(token: 2), "its begin after the backstop arms nothing")
    check(behind.requestStart() == .failFast, "presses fail fast behind it")
    check(behind.answered(token: 2, ok: false) == .recovered(tearDown: false), "its late answer recovers")
    check(MicStart.queueBackstopFactor > 1, "the backstop is longer than the watchdog it hands over to")
}
do {
    // A press while long dictation waits for its start cancels it.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.requestStart() == .join, "the second press of a double-tap waits on the pending start")
    check(mic.requestStop() == true, "a third press cancels: teardown queued behind the start")
    check(mic.phase == .starting(token: 1, wanted: false), "the start is no longer wanted")
    check(mic.answered(token: 1, ok: true) == .ignore && mic.phase == .idle, "its answer starts no session")
    check(mic.requestStart() == .dispatch(token: 2), "a press after the cancel starts anew")
    var stuck = MicStart()
    _ = stuck.requestStart()
    _ = stuck.requestStart()
    _ = stuck.requestStop()
    check(stuck.timedOut(token: 1, keyDown: false) == .notResponding(.nobody), "a cancelled lock entry that sticks fails no press")
}
do {
    // Late answers and timeouts of stale starts change nothing.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.requestStop()
    _ = mic.requestStart()
    check(mic.answered(token: 2, ok: true) == .started, "the newer start runs")
    check(mic.answered(token: 1, ok: false) == .ignore && mic.isRunning, "an older failure does not stop it")
    check(mic.timedOut(token: 1, keyDown: true) == .ignore && mic.isRunning, "an older timeout does not wedge it")
    check(mic.answered(token: 2, ok: true) == .ignore && mic.isRunning, "a second answer changes nothing")
    check(mic.timedOut(token: 2, keyDown: true) == .ignore && mic.isRunning, "a timeout after its answer changes nothing")
    check(mic.answered(token: 3, ok: true) == .ignore && mic.isRunning, "an answer of a start never dispatched changes nothing")
}
do {
    // Every sequence of presses, stops, answers and timeouts (up to 6
    // steps): a pending start is always the newest one dispatched (main
    // keeps its timer armed and drops older timers), and its timeout always
    // ends the wait, so no press waits forever.
    var bad = 0
    func explore(_ mic: MicStart, newest: Int, depth: Int) {
        if case .starting(let token, _) = mic.phase {
            if token != newest { bad += 1 }
            var probe = mic
            if probe.timedOut(token: token, keyDown: true) == .ignore || probe.phase != .wedged(token: token) { bad += 1 }
        }
        guard depth > 0 else { return }
        var next = mic
        if case .dispatch(let token) = next.requestStart() {
            if token != newest + 1 { bad += 1 }
            explore(next, newest: token, depth: depth - 1)
        } else {
            explore(next, newest: newest, depth: depth - 1)
        }
        next = mic; _ = next.requestStop(); explore(next, newest: newest, depth: depth - 1)
        for token in 1...3 {
            for ok in [true, false] {
                next = mic; _ = next.answered(token: token, ok: ok); explore(next, newest: newest, depth: depth - 1)
            }
            next = mic; _ = next.timedOut(token: token, keyDown: true); explore(next, newest: newest, depth: depth - 1)
        }
    }
    explore(MicStart(), newest: 0, depth: 6)
    check(bad == 0, "a pending start is always the newest, and its timeout always ends the wait (\(bad) bad states)")
}

// Stops that take a recording (MicStart.requestStopAndTake): the audio is
// taken on the audio queue after the engine stopped; a stop that does not
// come back in time falls back to the audio captured so far, wedges the
// recorder until it returns, and its late audio is dropped.
do {
    // In time: push-to-talk released while the engine runs.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.answered(token: 1, ok: true)
    check(mic.requestStopAndTake() == .dispatch(token: 2), "a release queues a stop that takes the recording")
    check(mic.phase == .idle && mic.stopsPending && mic.stopPending(token: 2), "the engine is no longer wanted, the recording is pending")
    check(!mic.isWedged, "a pending stop is not a wedge")
    check(mic.stopAnswered(token: 2) == .deliver, "its answer in time is the recording")
    check(!mic.stopsPending && !mic.stopPending(token: 2), "nothing pending after the answer")
    check(mic.stopTimedOut(token: 2, tookOver: true) == .ignore, "a watchdog after the answer changes nothing")
    check(mic.stopAnswered(token: 2) == .ignore, "a second answer is not delivered again")
    check(mic.requestStart() == .dispatch(token: 3), "the next press starts a new engine")
}
do {
    // Released while the start is pending: the stop runs right after it.
    var mic = MicStart()
    _ = mic.requestStart()
    check(mic.requestStopAndTake() == .dispatch(token: 2), "a release while starting queues the stop behind the start")
    check(mic.phase == .starting(token: 1, wanted: false), "the start is no longer wanted (the stop tears it down)")
    check(mic.answered(token: 1, ok: true) == .ignore, "the start's answer starts nothing")
    check(mic.stopAnswered(token: 2) == .deliver, "the stop's answer is the recording")
}
do {
    // No engine runs or is about to: take on the main thread, nothing queued.
    var idle = MicStart()
    check(idle.requestStopAndTake() == .takeNow && !idle.stopsPending, "no engine: take now, no stop queued")
    var unwanted = MicStart()
    _ = unwanted.requestStart()
    _ = unwanted.requestStop()
    check(unwanted.requestStopAndTake() == .takeNow, "a teardown already queued: take now")
    var wedged = MicStart()
    _ = wedged.requestStart()
    _ = wedged.timedOut(token: 1, keyDown: true)
    check(wedged.requestStopAndTake() == .takeNow && wedged.isWedged, "a stuck start: take now, still wedged")
}
do {
    // Not back in time: the fallback goes on, presses fail fast, the late
    // answer is dropped and brings the recorder back.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.answered(token: 1, ok: true)
    _ = mic.requestStopAndTake()
    check(mic.stopTimedOut(token: 2, tookOver: true) == .fellBack, "a stop not back in time falls back to the audio so far")
    check(mic.isWedged && !mic.stopsPending && !mic.stopPending(token: 2), "wedged, no longer pending")
    check(mic.requestStart() == .failFast, "presses fail fast behind the stuck stop")
    check(mic.stopTimedOut(token: 2, tookOver: true) == .ignore, "the fallback happens once")
    check(mic.stopAnswered(token: 2) == .late, "its late answer is dropped, not delivered")
    check(!mic.isWedged && mic.phase == .idle, "and the recorder is back")
    check(mic.stopAnswered(token: 2) == .ignore, "a repeated late answer changes nothing")
    check(mic.requestStart() == .dispatch(token: 3), "presses start the engine again")
}
do {
    // The stop took the audio already when its watchdog fired: wait for its
    // answer (a main-queue hop away), no fallback, no wedge.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.answered(token: 1, ok: true)
    _ = mic.requestStopAndTake()
    check(mic.stopTimedOut(token: 2, tookOver: false) == .answerComing, "the stop has the audio: wait for it")
    check(mic.stopPending(token: 2) && !mic.isWedged, "still pending, not wedged")
    check(mic.stopAnswered(token: 2) == .deliver, "its answer is the recording")
}
do {
    // A stuck stop and a stuck start behind it: wedged until both returned.
    var mic = MicStart()
    _ = mic.requestStart()
    _ = mic.answered(token: 1, ok: true)
    _ = mic.requestStopAndTake()                      // stop 2
    check(mic.requestStart() == .dispatch(token: 3), "a press right after the release starts behind the stop")
    _ = mic.stopTimedOut(token: 2, tookOver: true)
    check(mic.requestStart() == .failFast, "a new press fails fast while the stop is stuck")
    check(mic.timedOut(token: 3, keyDown: true) == .notResponding(.heldPress), "the start behind it fails its press")
    check(mic.stopAnswered(token: 2) == .late && mic.isWedged, "the stop returning does not end the start's wedge")
    check(mic.answered(token: 3, ok: true) == .recovered(tearDown: true) && !mic.isWedged, "the start returning does")
}
do {
    // Every sequence of presses, stops, takes, answers and timeouts (up to 5
    // steps): a stop's audio is used at most once (its answer in time or its
    // fallback, never both), a pending stop's fallback always ends the wait,
    // and the recorder is wedged exactly while a start or a fallen-back stop
    // has not answered.
    var bad = 0
    func explore(_ mic: MicStart, used: Set<Int>, depth: Int) {
        var wedgedStart = false
        if case .wedged = mic.phase { wedgedStart = true }
        if mic.isWedged != (wedgedStart || !mic.stuckStops.isEmpty) { bad += 1 }
        if !mic.pendingStops.isDisjoint(with: mic.stuckStops) { bad += 1 }
        if !mic.stuckStops.isEmpty, case .dispatch = { var m = mic; return m.requestStart() }() { bad += 1 }
        for token in mic.pendingStops {
            var probe = mic
            if probe.stopTimedOut(token: token, tookOver: true) != .fellBack || probe.stopPending(token: token) { bad += 1 }
        }
        guard depth > 0 else { return }
        var next = mic
        _ = next.requestStart(); explore(next, used: used, depth: depth - 1)
        next = mic; _ = next.requestStop(); explore(next, used: used, depth: depth - 1)
        next = mic; _ = next.requestStopAndTake(); explore(next, used: used, depth: depth - 1)
        for token in 1...3 {
            next = mic; _ = next.answered(token: token, ok: true); explore(next, used: used, depth: depth - 1)
            next = mic; _ = next.timedOut(token: token, keyDown: true); explore(next, used: used, depth: depth - 1)
            next = mic
            if next.stopAnswered(token: token) == .deliver {
                if used.contains(token) { bad += 1 }
                explore(next, used: used.union([token]), depth: depth - 1)
            } else {
                explore(next, used: used, depth: depth - 1)
            }
            for tookOver in [true, false] {
                next = mic
                if next.stopTimedOut(token: token, tookOver: tookOver) == .fellBack {
                    if used.contains(token) || !tookOver { bad += 1 }
                    explore(next, used: used.union([token]), depth: depth - 1)
                } else {
                    explore(next, used: used, depth: depth - 1)
                }
            }
        }
    }
    explore(MicStart(), used: [], depth: 5)
    check(bad == 0, "a stop's audio is used once, its fallback ends the wait, wedged exactly while one is stuck (\(bad) bad states)")
}

// Failed recordings are moved (not copied, not deleted) into their folder,
// which keeps at most maxCount files and none older than maxAge.
do {
    let failedDir = temporary.appendingPathComponent("failed", isDirectory: true)
    let source = temporary.appendingPathComponent("voiceinput-ptt-1-\(UUID().uuidString).wav")
    fm.createFile(atPath: source.path, contents: Data([1, 2, 3]))
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let kept = FailedRecordings.keep(source.path, in: failedDir, now: now)
    check(kept != nil && fm.fileExists(atPath: kept!.path), "failed recording kept")
    check(!fm.fileExists(atPath: source.path), "failed recording moved, not copied")
    check(kept?.lastPathComponent.hasSuffix(source.lastPathComponent) == true, "kept name ends with the original name")
    check(FailedRecordings.keep(temporary.appendingPathComponent("missing.wav").path, in: failedDir) == nil,
          "a missing file is not kept")
    // Things in the folder that keep() did not make: never pruned.
    let foreignFolder = failedDir.appendingPathComponent("20200101-000000-voiceinput-ptt-1-\(UUID().uuidString).wav")
    try? fm.createDirectory(at: foreignFolder, withIntermediateDirectories: true)
    let userFile = failedDir.appendingPathComponent("notes.wav")
    fm.createFile(atPath: userFile.path, contents: Data([1]))
    let link = failedDir.appendingPathComponent("20200101-000000-voiceinput-ptt-2-\(UUID().uuidString).wav")
    try? fm.createSymbolicLink(at: link, withDestinationURL: userFile)
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: userFile.path)
    let foreign = Set([foreignFolder.lastPathComponent, userFile.lastPathComponent, link.lastPathComponent])
    var extras: [String] = []
    for i in 0..<(FailedRecordings.maxCount + 5) {
        let extra = PTTRecordings.newURL(in: temporary, pid: Int32(1000 + i))
        extras.append(extra.lastPathComponent)
        fm.createFile(atPath: extra.path, contents: Data([1]))
        FailedRecordings.keep(extra.path, in: failedDir, now: now.addingTimeInterval(Double(i + 1)))
    }
    var names = (try? fm.contentsOfDirectory(atPath: failedDir.path)) ?? []
    let ours = names.filter { !foreign.contains($0) }
    check(ours.count == FailedRecordings.maxCount, "at most maxCount kept (\(ours.count))")
    check(!names.contains { $0.hasSuffix(source.lastPathComponent) }, "the oldest went first")
    check(names.contains { $0.hasSuffix(extras.last!) }, "the newest stays")
    check(foreign.isSubset(of: Set(names)), "folders, links and other files are not counted or pruned")
    FailedRecordings.prune(in: failedDir, now: now.addingTimeInterval(FailedRecordings.maxAge + 100))
    names = (try? fm.contentsOfDirectory(atPath: failedDir.path)) ?? []
    check(Set(names) == foreign, "older than maxAge: ours removed, the rest left (\(names))")
    check(FailedRecordings.isKeptName("20261222-101010-voiceinput-ptt-12-\(UUID().uuidString).wav"), "kept push-to-talk name")
    check(FailedRecordings.isKeptName("20261222-101010-voiceinput-seg-12-ab3-4.wav"), "kept segment name")
    check(FailedRecordings.isKeptName("20261222-101010-voiceinput-seg-ab3-4.wav"), "kept old segment name")
    check(!FailedRecordings.isKeptName("20261222-101010-other.wav"), "other recordings")
    check(!FailedRecordings.isKeptName("2026122-101010-voiceinput-ptt-1-x.wav"), "bad date")
    check(!FailedRecordings.isKeptName("20261222-101010-voiceinput-ptt-1/x.wav"), "no path separators")
    check(!FailedRecordings.isKeptName("20261222-101010-voiceinput-ptt-.wav"), "empty name")
    let unwritable = temporary.appendingPathComponent("file-not-dir")
    fm.createFile(atPath: unwritable.path, contents: Data([1]))
    let stays = temporary.appendingPathComponent("stays.wav")
    fm.createFile(atPath: stays.path, contents: Data([1]))
    check(FailedRecordings.keep(stays.path, in: unwritable.appendingPathComponent("sub")) == nil
          && fm.fileExists(atPath: stays.path), "folder cannot be made: the recording stays where it was")
}

// Answer deadlines: only the oldest request is timed, from when the worker
// could start on it.
do {
    let t0 = Date(timeIntervalSince1970: 1000)
    var clock = RequestClock()
    clock.sent(.recording("/a.wav"), budget: 10, now: t0)
    check(!clock.overdue(now: t0.addingTimeInterval(1000)), "not timed before the worker is ready")
    clock.becameReady(now: t0.addingTimeInterval(5))
    check(!clock.overdue(now: t0.addingTimeInterval(15)), "budget counts from ready")
    check(clock.overdue(now: t0.addingTimeInterval(15.5)), "overdue past the budget")
    clock.sent(.segment(1), budget: 3, now: t0.addingTimeInterval(6))
    clock.answered(.recording("/a.wav"), now: t0.addingTimeInterval(14))
    check(!clock.overdue(now: t0.addingTimeInterval(16.9)), "the next one counts from the answer before it")
    check(clock.overdue(now: t0.addingTimeInterval(17.1)), "and has its own budget")
    clock.answered(.segment(1), now: t0.addingTimeInterval(17))
    check(clock.isEmpty && !clock.overdue(now: t0.addingTimeInterval(1000)), "nothing pending: never overdue")
    clock.sent(.segment(2), budget: 1, now: t0.addingTimeInterval(100))
    check(clock.overdue(now: t0.addingTimeInterval(101.5)), "sent after ready: counts from the send")
    clock.answered(.segment(99), now: t0.addingTimeInterval(101))
    check(clock.queue.count == 1, "an unknown answer changes nothing")
    clock.reset()
    check(clock.isEmpty && clock.headSince == nil, "reset clears")

    // Abandoned requests: the compute budget is not what bounds them; once
    // abandoned, the one the worker is on gets `grace`, counted from when it
    // was abandoned or from when the worker could start on it, whichever is
    // later. Not while the worker is not ready.
    var waiting = RequestClock()
    waiting.sent(.segment(1), budget: 100, now: t0)
    waiting.sent(.recording("/b.wav"), budget: 100, now: t0)
    waiting.abandon([.segment(1)], now: t0.addingTimeInterval(1))
    check(!waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(60)), "not ready: never overdue")
    waiting.becameReady(now: t0.addingTimeInterval(10))
    check(!waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(14.9)), "grace from ready (later)")
    check(waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(15.1)), "past the grace")
    check(!waiting.overdue(now: t0.addingTimeInterval(15.1)), "the compute budget is still far")
    waiting.answered(.segment(1), now: t0.addingTimeInterval(16))
    check(waiting.abandonedAt.isEmpty, "an answer forgets the abandonment")
    check(!waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(100)), "a wanted head is never abandoned-overdue")
    waiting.sent(.segment(2), budget: 100, now: t0.addingTimeInterval(20))
    waiting.abandon([.segment(2), .segment(77)], now: t0.addingTimeInterval(30))
    check(waiting.abandonedAt.keys.count == 1, "only queued requests can be abandoned")
    check(!waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(34)), "behind a wanted head: not timed")
    waiting.answered(.recording("/b.wav"), now: t0.addingTimeInterval(32))
    check(!waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(36.9)), "head since 32, abandoned at 30")
    check(waiting.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(37.1)), "grace from when it became the head")
    var running = RequestClock()
    running.becameReady(now: t0)
    running.sent(.segment(5), budget: 100, now: t0)
    running.abandon([.segment(5)], now: t0.addingTimeInterval(10))
    check(!running.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(14.9)), "grace from the abandonment (later)")
    check(running.abandonedHeadOverdue(grace: 5, now: t0.addingTimeInterval(15.1)), "then overdue")
    waiting.restart()
    waiting.sent(.segment(3), budget: 1, now: t0.addingTimeInterval(40))
    check(!waiting.overdue(now: t0.addingTimeInterval(100)), "after restart nothing is timed before ready")
    check(RequestClock.budget(audioSeconds: 30) == 90, "budget: 60 s plus the audio length")
    let wav = temporary.appendingPathComponent("ten-seconds.wav")
    fm.createFile(atPath: wav.path, contents: Data(count: 44 + 320_000))
    check(abs(RequestClock.audioSeconds(wavPath: wav.path) - 10) < 0.001, "audio length from the WAV size")
    check(RequestClock.audioSeconds(wavPath: "/nonexistent.wav") == 0, "missing WAV: zero")
}

// The worker's stdin writer: the main thread never waits on the pipe, a full
// backlog refuses at once, and a pipe whose reader is gone fails every
// queued line through onFailure, on the main queue, in order.
do {
    signal(SIGPIPE, SIG_IGN)
    let pipe = Pipe()
    let writer = RequestWriter(handle: pipe.fileHandleForWriting, maxBacklog: 8)
    var failed: [RequestClock.Key] = []
    writer.onFailure = { failed.append($0) }
    let big = Data(repeating: 0x41, count: 40_000)  // two fill the pipe
    let start = Date()
    var accepted = 0
    for i in 0..<20 where writer.send(big, tag: .segment(i)) { accepted += 1 }
    check(Date().timeIntervalSince(start) < 0.5, "sends never block on a full pipe")
    check(accepted == 8, "the backlog is bounded (\(accepted) accepted)")
    // The reader goes away: the stuck write and the rest fail.
    try? pipe.fileHandleForReading.close()
    let deadline = Date().addingTimeInterval(5)
    while failed.count < 7 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    check(failed.count >= 7 && failed.count <= 8, "queued lines fail once the reader is gone (\(failed.count))")
    check(failed == failed.sorted { a, b in
        if case .segment(let x) = a, case .segment(let y) = b { return x < y }
        return false
    }, "failures come in order")
    check(writer.broken && writer.backlog == 0, "broken, nothing left queued")
    check(!writer.send(Data("x".utf8), tag: .segment(99)), "a broken writer refuses")

    // A reader that reads: every line arrives, nothing fails.
    let good = Pipe()
    let fine = RequestWriter(handle: good.fileHandleForWriting)
    var fineFailures = 0
    fine.onFailure = { _ in fineFailures += 1 }
    for i in 0..<5 { check(fine.send(Data("{\"n\":\(i)}".utf8), tag: .segment(i)), "line \(i) queued") }
    check(!fine.send(Data("x".utf8), tag: nil) || true, "control line")
    fine.close()
    check(!fine.send(Data("late".utf8), tag: .segment(9)), "closed: refused")
    let text = String(decoding: good.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    check(text.hasPrefix("{\"n\":0}\n{\"n\":1}\n") && text.split(separator: "\n").count == 6, "lines written in order, then EOF")
    check(fineFailures == 0 && fine.backlog == 0, "no failures")
}

// Installing a downloaded model never leaves no model folder: the old one
// is moved aside, the new one moved in, the old one removed; if the move in
// fails the old one is put back; an aside left by a crash is recovered.
do {
    let models = temporary.appendingPathComponent("models", isDirectory: true)
    let final = models.appendingPathComponent("M", isDirectory: true)
    let partial = models.appendingPathComponent("M.partial", isDirectory: true)
    func make(_ dir: URL, _ content: String) {
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        fm.createFile(atPath: dir.appendingPathComponent("weights").path, contents: Data(content.utf8))
    }
    func content(_ dir: URL) -> String? {
        (try? Data(contentsOf: dir.appendingPathComponent("weights"))).map { String(decoding: $0, as: UTF8.self) }
    }
    func entries() -> [String] { ((try? fm.contentsOfDirectory(atPath: models.path)) ?? []).sorted() }
    make(final, "old"); make(partial, "new")
    do { try ModelInstall.install(partial, as: final) } catch { check(false, "install: \(error)") }
    check(content(final) == "new" && entries() == ["M"], "replaced, nothing left aside (\(entries()))")

    make(partial, "newer")
    var calls = 0
    let failingMove: (URL, URL) throws -> Void = { from, to in
        calls += 1
        if calls == 2 { throw CocoaError(.fileWriteOutOfSpace) }   // moving the new one in
        try fm.moveItem(at: from, to: to)
    }
    var threw = false
    do { try ModelInstall.install(partial, as: final, move: failingMove) } catch { threw = true }
    check(threw && content(final) == "new", "the move in failed: the old model is back")
    check(content(partial) == "newer" && entries() == ["M", "M.partial"], "nothing else changed (\(entries()))")

    // A process that died between the two moves: no model folder, an aside.
    let aside = models.appendingPathComponent(".M.old-\(UUID().uuidString)", isDirectory: true)
    try? fm.moveItem(at: final, to: aside)
    ModelInstall.recoverAside(final)
    check(content(final) == "new" && !fm.fileExists(atPath: aside.path), "an aside is put back")
    let stray = models.appendingPathComponent(".M.old-\(UUID().uuidString)", isDirectory: true)
    make(stray, "older")
    let foreign = models.appendingPathComponent(".M.old-keep-me", isDirectory: true)
    make(foreign, "x")
    ModelInstall.recoverAside(final)
    check(content(final) == "new" && !fm.fileExists(atPath: stray.path), "with a model folder, an aside is removed")
    check(fm.fileExists(atPath: foreign.path), "names not made by install are left")
    make(final.deletingLastPathComponent().appendingPathComponent("Fresh.partial"), "first")
    let fresh = models.appendingPathComponent("Fresh", isDirectory: true)
    do { try ModelInstall.install(models.appendingPathComponent("Fresh.partial"), as: fresh) } catch { check(false, "\(error)") }
    check(content(fresh) == "first", "first install: no old folder")
}

// A repair asked for while another model downloads waits for that download
// to stop instead of being dropped; choosing the selected model again loads
// it when nothing is running for it.
do {
    let a = "Qwen3-ASR-0.6B-MLX-8bit", b = "Qwen3-ASR-1.7B-MLX-8bit"
    check(ModelRepair.action(target: b, downloading: nil) == .start, "nothing downloading: repair now")
    check(ModelRepair.action(target: b, downloading: a) == .stopOtherDownloadFirst, "another model downloading: stop it first")
    check(ModelRepair.action(target: b, downloading: b) == .followDownload, "its own download: show it")
    check(ModelRepair.reselectLoads(ready: false, workerRunning: false, downloadingIt: false, switchWaiting: false),
          "no worker, nothing downloading: re-choosing loads it")
    check(!ModelRepair.reselectLoads(ready: true, workerRunning: true, downloadingIt: false, switchWaiting: false), "running: nothing")
    check(!ModelRepair.reselectLoads(ready: false, workerRunning: true, downloadingIt: false, switchWaiting: false), "loading: nothing")
    check(!ModelRepair.reselectLoads(ready: false, workerRunning: false, downloadingIt: true, switchWaiting: false), "downloading: nothing")
    check(!ModelRepair.reselectLoads(ready: false, workerRunning: false, downloadingIt: false, switchWaiting: true), "waiting for a stop: nothing")
}

// Choosing a model that needs a download while the one in use works.
do {
    let small = "Qwen3-ASR-0.6B-MLX-8bit", large = "Qwen3-ASR-1.7B-MLX-8bit"
    typealias H = ModelHandover
    func choose(_ target: String, pending: String? = nil, onDisk: Bool = false, usable: Bool = true, reloads: Bool = false) -> H.Choice {
        H.choose(target: target, selected: small, pending: pending, targetOnDisk: onDisk, selectedUsable: usable, reloads: reloads)
    }
    // 1. The model in use goes on.
    check(choose(large) == .downloadThenSwitch, "needs a download: the one in use works on")
    check(choose(large, onDisk: true) == .switchNow, "on this Mac: switch now")
    check(choose(large, usable: false) == .switchNow, "nothing usable: download it as the selected one")
    check(choose(small) == .nothing, "the model in use again, nothing pending")
    // 4. Back to the model in use.
    check(choose(small, pending: large) == .cancelPending, "the model in use again: no switch")
    check(choose(small, pending: large, reloads: true) == .reload, "its worker is gone: load it again")
    check(H.selectedUsable(ready: true, onDisk: false, exited: false, damaged: false), "ready")
    check(H.selectedUsable(ready: false, onDisk: true, exited: false, damaged: false), "still loading")
    check(!H.selectedUsable(ready: false, onDisk: false, exited: false, damaged: false), "still downloading")
    check(!H.selectedUsable(ready: false, onDisk: true, exited: true, damaged: false), "its worker is gone")
    check(!H.selectedUsable(ready: false, onDisk: true, exited: false, damaged: true), "damaged")

    // 2. Downloaded: takes over only when nothing would be lost.
    check(H.afterDownload(model: large, pending: large, ended: .downloaded) == .switchWhenIdle, "downloaded: switch")
    check(H.afterDownload(model: large, pending: nil, ended: .downloaded) == .offer, "switch cancelled meanwhile: only offered")
    check(H.mayTakeOver(idle: true, tapPending: false, transcriptionsPending: false, relaunching: false), "idle: switch")
    check(!H.mayTakeOver(idle: false, tapPending: false, transcriptionsPending: false, relaunching: false), "recording")
    check(!H.mayTakeOver(idle: true, tapPending: true, transcriptionsPending: false, relaunching: false), "between two taps")
    check(!H.mayTakeOver(idle: true, tapPending: false, transcriptionsPending: true, relaunching: false), "transcribing")
    check(!H.mayTakeOver(idle: true, tapPending: false, transcriptionsPending: false, relaunching: true), "relaunching")
    // The new one does not load: back to the one before.
    check(H.fallback(target: large, selected: small, selectedUsable: true, fallback: nil) == small, "back to the one that worked")
    check(H.fallback(target: large, selected: small, selectedUsable: false, fallback: nil) == nil, "nothing to go back to")
    check(H.fallback(target: small, selected: large, selectedUsable: true, fallback: small) == nil, "back by choice while the new one loads")
    check(H.fallback(target: small, selected: small, selectedUsable: true, fallback: nil) == nil, "reload")

    // 3. No model came: the one in use goes on, the line offers to go on.
    check(H.afterDownload(model: large, pending: large, ended: .cancelled) == .stop(.paused), "cancelled")
    check(H.afterDownload(model: large, pending: large, ended: .diskFull) == .stop(.failed), "disk full: no automatic retry")
    check(H.afterDownload(model: large, pending: large, ended: .failed) == .retryLater, "failed: tried again")
    check(H.afterDownload(model: large, pending: nil, ended: .failed) == .stop(.failed), "failed, not chosen: no automatic retry")

    // 5. Quitting at any point: what is saved, and what the next launch does.
    func relaunch(selected: String, fallback: String? = nil, pending: String? = nil, paused: Bool = false,
                  onDisk: [String]) -> StartupModel.Plan {
        let saved = H.saved(selected: selected, fallback: fallback, pending: pending, paused: paused)
        return StartupModel.plan(saved: saved.selected, pending: saved.pending, onDisk: onDisk, buildDefault: large,
                                 choices: [small, large])
    }
    typealias Plan = StartupModel.Plan
    check(relaunch(selected: small, pending: large, onDisk: [small]) == Plan(use: small, download: large),
          "quit while downloading: the old one works, the download goes on")
    check(relaunch(selected: small, pending: large, paused: true, onDisk: [small]) == Plan(use: small), "cancelled: not started again")
    check(relaunch(selected: small, onDisk: [small, large]) == Plan(use: small), "no switch pending: stays")
    check(relaunch(selected: small, pending: large, onDisk: [small, large]) == Plan(use: large, fallback: small),
          "quit after the download, before the switch")
    check(relaunch(selected: large, fallback: small, onDisk: [small, large]) == Plan(use: large, fallback: small),
          "quit while the new one was loading")
    check(relaunch(selected: large, onDisk: [small, large]) == Plan(use: large), "switched")
    func plan(_ saved: String?, _ pending: String?, _ onDisk: [String]) -> Plan {
        StartupModel.plan(saved: saved, pending: pending, onDisk: onDisk, buildDefault: large, choices: [small, large])
    }
    // Settings of earlier versions: the undownloaded model saved as the choice.
    check(plan(large, nil, [small]) == Plan(use: small, download: large), "old setting: use the model on this Mac")
    check(plan(small, nil, [large]) == Plan(use: large, download: small), "the other way round")
    // 7. No model on this Mac: as before.
    check(plan(nil, nil, []) == Plan(), "fresh install: ask")
    check(plan(large, nil, []) == Plan(use: large), "chosen, not downloaded yet, nothing else")
    check(plan(small, large, []) == Plan(use: large), "both gone: download the one wanted")
    check(plan(nil, nil, [small]) == Plan(use: small), "a model on this Mac: no question")
    check(plan("Qwen3-ASR-9B", "Qwen3-ASR-9B", []) == Plan(), "unknown names: ask")

    // 6. The pending model's line, and the press while it downloads.
    check(BackgroundDownload.line(model: large, selected: small, running: true, stopping: false, stopped: nil) == .downloading,
          "the pending download has its menu line")
    check(BlockedPress.reason(BlockedPress.State(ready: true)) == nil, "a background download is not in the way")
    check(L10n.format(.pendingStarted, chinese: true, "1.7B") == "正在下载 1.7B，下好会自动切换，现在可以继续用", "told at the choice")
    check(L10n.format(.modelMenuUsing, chinese: true, "0.6B") == "识别模型：正在用 0.6B", "which one is in use")
    check(L10n.format(.pendingDownloading, chinese: true, "Qwen3-ASR 1.7B", 42) == "正在下载“Qwen3-ASR 1.7B”：42%，下好自动切换，点此查看", "which one downloads")
    for chinese in [true, false] {
        for key in [L10n.Key.pendingStarted, .pendingCancelled, .pendingDiskFull, .switched, .switchFailed, .switchedModelDamaged] {
            let text = L10n.text(key, chinese: chinese)
            check(!["—", "–", "!", "！"].contains { text.contains($0) }, "no dash or exclamation mark: \(text)")
        }
    }
}

// A damaged model whose files all have the right size, across launches.
do {
    let small = "Qwen3-ASR-0.6B-MLX-8bit", large = "Qwen3-ASR-1.7B-MLX-8bit"
    let fm = FileManager.default
    let root = temporary.appendingPathComponent("damaged", isDirectory: true)
    let resources = root.appendingPathComponent("Resources", isDirectory: true)
    let support = root.appendingPathComponent("support", isDirectory: true)
    let hash = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"  // "hello"
    func manifest(_ name: String) -> ModelManifest {
        try! JSONDecoder().decode(ModelManifest.self, from: Data("""
        {"model": "\(name)", "sources": ["https://a.example/", "https://b.example/", "https://c.example/"],
         "files": [{"name": "weights", "size": 5, "sha256": "\(hash)"}]}
        """.utf8))
    }
    func put(_ name: String, _ text: String, in parent: URL) {
        let directory = parent.appendingPathComponent(name, isDirectory: true)
        try! fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: directory.appendingPathComponent("weights"))
        try! JSONEncoder().encode(manifest(name)).write(to: directory.appendingPathComponent(".voiceinput-manifest.json"))
    }
    put(small, "hello", in: support)
    put(large, "jello", in: support)
    // Each launch reads the settings anew, from a file of this test.
    let suite = root.appendingPathComponent("settings").path
    func marks() -> DamagedModels { DamagedModels(defaults: UserDefaults(suiteName: suite)!) }
    func launch(saved: String, pending: String?) -> StartupModel.Plan {
        let onDisk = [small, large].filter {
            ModelLocator.loadable(resources: resources, manifest: manifest($0), damaged: marks().contains($0), support: support) != nil
        }
        return StartupModel.plan(saved: saved, pending: pending, onDisk: onDisk, buildDefault: large, choices: [small, large])
    }
    check(ModelLocator.existing(resources: resources, manifest: manifest(large), support: support) != nil, "it looks complete")
    check(launch(saved: small, pending: large) == StartupModel.Plan(use: large, fallback: small), "not known to be damaged: loaded")
    marks().insert(large)
    marks().insert(large)
    check(UserDefaults(suiteName: suite)!.stringArray(forKey: DamagedModels.key) == [large], "kept in the settings, once")
    check(launch(saved: small, pending: large) == StartupModel.Plan(use: small, download: large),
          "quit during the repair: the good model works, the repair goes on")
    check(launch(saved: large, pending: nil) == StartupModel.Plan(use: small, download: large), "saved as the choice: the same")
    for ended in [ModelHandover.Ended.cancelled, .failed, .diskFull] {
        marks().downloadEnded(large, ended)
        check(marks().contains(large), "\(ended): still damaged")
    }
    marks().downloadEnded(small, .downloaded)
    check(marks().contains(large), "another model's download does not clear it")
    // The only model: selected but not loadable, so prepareDaemon downloads it.
    try! fm.removeItem(at: support.appendingPathComponent(small))
    check(launch(saved: large, pending: nil) == StartupModel.Plan(use: large), "the only model")
    check(ModelLocator.loadable(resources: resources, manifest: manifest(large), damaged: marks().contains(large), support: support) == nil,
          "not loaded again: repaired")
    // A model inside the app is not the damaged download.
    put(large, "hello", in: resources.appendingPathComponent("models", isDirectory: true))
    check(ModelLocator.loadable(resources: resources, manifest: manifest(large), damaged: true, support: support) != nil, "bundled")
    marks().downloadEnded(large, .downloaded)
    check(!marks().contains(large), "repaired and verified: cleared")
}

// The download thread has queued its result when the main thread handles
// "Cancel Download": the cancel wins.
do {
    let small = "Qwen3-ASR-0.6B-MLX-8bit", large = "Qwen3-ASR-1.7B-MLX-8bit"
    func finish(_ result: Result<URL, Error>, cancelFirst: Bool) -> ModelHandover.Ended {
        let downloader = ModelDownloader(resources: temporary, modelName: large)
        var ended: ModelHandover.Ended?
        let queued = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            DispatchQueue.main.async { ended = ModelHandover.Ended(result, cancelled: downloader.isCancelled) }
            queued.signal()
        }
        queued.wait()  // main is busy here, as with a click: the result waits
        if cancelFirst { downloader.cancel() }
        while ended == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return ended!
    }
    let failure = Result<URL, Error>.failure(DownloadError.allSourcesFailed("weights"))
    let success = Result<URL, Error>.success(temporary)
    let full = Result<URL, Error>.failure(DownloadError.insufficientSpace(1))
    for result in [failure, success, full] {
        let ended = finish(result, cancelFirst: true)
        check(ended == .cancelled, "cancel before \(result)")
        check(ModelHandover.afterDownload(model: large, pending: large, ended: ended) == .stop(.paused), "paused, no retry")
    }
    check(finish(failure, cancelFirst: false) == .failed, "failed")
    check(finish(success, cancelFirst: false) == .downloaded, "downloaded")
    check(finish(full, cancelFirst: false) == .diskFull, "disk full")
    check(finish(.failure(DownloadError.cancelled), cancelFirst: false) == .cancelled, "stopped by the downloader")
    // A download stopped by the app for a switch or a repair: how it ended
    // makes no difference.
    check(ModelSwitch.finish(model: large, selected: small, switchWaiting: true) == .loadSelected, "stopped for a switch")

    func retries(_ model: String, cancelled: Bool = false, paused: Bool = false, pending: String? = large) -> Bool {
        ModelHandover.retriesAutomatically(model: model, selected: small, cancelled: cancelled, pending: pending, paused: paused)
    }
    check(retries(large) && retries(small), "failed: tried again")
    check(!retries(large, paused: true), "pending, cancelled: not again")
    check(!retries(small, cancelled: true), "selected, cancelled: not again")
    check(!retries(large, pending: nil), "not chosen any more: not again")
}

// Right ⌘ pressed while the app cannot record: the reason, and its message.
do {
    typealias State = BlockedPress.State
    func reason(_ change: (inout State) -> Void) -> BlockedPress.Reason? {
        var state = State()
        change(&state)
        return BlockedPress.reason(state)
    }
    check(reason { $0.ready = true } == nil, "ready: the press records")
    check(reason { _ in } == .loading, "checking or loading the model")
    check(reason { $0.relaunching = true; $0.ready = true; $0.microphoneMissing = true } == .loading, "relaunching for the permission just granted")
    check(reason { $0.downloadPercent = 79 } == .downloading(percent: 79), "downloading, with the percent")
    check(reason { $0.downloadPercent = 79; $0.switchWaiting = true } == .loading, "that download is being stopped for a switch")
    check(reason { $0.downloadPercent = 79; $0.downloadCancelled = true } == .downloadCancelled, "cancelled, still stopping")
    check(reason { $0.downloadCancelled = true } == .downloadCancelled, "cancelled")
    check(reason { $0.retrySeconds = 30 } == .downloadRetry(seconds: 30), "failed, waiting to retry")
    check(reason { $0.retrySeconds = 0 } == .downloadRetry(seconds: 1), "never 0 seconds")
    check(reason { $0.diskFull = true } == .diskFull, "disk full")
    check(reason { $0.workerExited = true } == .workerExited, "worker gone")
    check(reason { $0.workerExited = true; $0.modelDamaged = true } == .modelDamaged, "damaged model over worker gone")
    check(reason { $0.workerExited = true; $0.appIncomplete = true } == .appIncomplete, "bundled model over worker gone")
    check(reason { $0.appIncomplete = true } == .appIncomplete, "no manifest in the app")
    check(reason { $0.workerExited = true; $0.modelDamaged = true; $0.repairQueued = true; $0.switchWaiting = true } == .repairWaiting,
          "the repair waits for another download to stop")
    check(reason { $0.ready = true; $0.microphoneMissing = true } == .noMicrophone, "ready, no Microphone")
    check(reason { $0.downloadPercent = 79; $0.microphoneMissing = true } == .noMicrophone, "downloading would not be enough")

    let expected: [(BlockedPress.Reason, String, String)] = [
        (.loading, "模型加载中，请稍候", "Loading model…"),
        (.repairWaiting, "正在停止另一个模型的下载，之后重新下载损坏的文件…", "Stopping the other model’s download, then downloading the damaged files again…"),
        (.downloading(percent: 79), "正在下载模型 79%，下载好就能用", "Downloading the model: 79%. You can use it once that’s done"),
        (.downloadRetry(seconds: 30), "模型下载失败，30 秒后自动重试。想现在重试，点菜单栏图标，再点第一行",
         "Model download failed, retrying in 30 s. To retry now, click the menu bar icon, then the first line"),
        (.downloadCancelled, "模型下载已取消。点菜单栏图标，再点第一行继续下载", "Model download cancelled. Click the menu bar icon, then the first line to resume"),
        (.diskFull, "磁盘空间不足，模型没下载完。清理后点菜单栏图标，再点第一行重试",
         "Not enough disk space for the model. Free some space, then click the menu bar icon and the first line"),
        (.modelDamaged, "模型文件已损坏。点菜单栏图标，再点第一行重新下载", "Model files are damaged. Click the menu bar icon, then the first line to download again"),
        (.appIncomplete, "软件自带的模型文件有问题，请重新安装 VoiceInput", "The model files inside the app are incomplete. Install VoiceInput again"),
        (.workerExited, "转写服务已退出。点菜单栏图标，选“重新启动 VoiceInput”", "The transcription service stopped. Click the menu bar icon and choose Restart VoiceInput"),
        (.micNotResponding, "麦克风没有响应，请退出 VoiceInput 再重新打开", "The microphone isn’t responding. Quit VoiceInput and open it again."),
        (.micStartFailed, "麦克风没启动成功。再试一次，或点菜单栏图标，在“麦克风”里换一个",
         "The microphone did not start. Try again, or click the menu bar icon and pick another one under Microphone"),
        (.noMicrophone, "没有麦克风权限。点菜单栏图标，选“打开麦克风设置”", "No Microphone permission. Click the menu bar icon and choose Open Microphone settings"),
    ]
    for (reason, zh, en) in expected {
        check(BlockedPress.message(reason, chinese: true) == zh, "\(reason) zh")
        check(BlockedPress.message(reason, chinese: false) == en, "\(reason) en")
        for text in [zh, en] {
            check(!["—", "–", "!", "！"].contains { text.contains($0) }, "no dash or exclamation mark: \(text)")
        }
    }
    // The menu items named in the messages are the ones in the menu.
    for chinese in [true, false] {
        let restart = L10n.text(.restart, chinese: chinese)
        check(BlockedPress.message(.workerExited, chinese: chinese).contains(restart), "names the restart item")
        let microphone = L10n.format(.openSetting, chinese: chinese, L10n.text(.microphone, chinese: chinese))
        check(BlockedPress.message(.noMicrophone, chinese: chinese).contains(microphone.replacingOccurrences(of: "…", with: "")), "names the settings item")
    }

    // The microphone did not start: said while the key is down, once.
    check(BlockedPress.micFailure(notResponding: true, keyDown: true) == .micNotResponding, "stuck")
    check(BlockedPress.micFailure(notResponding: false, keyDown: true) == .micStartFailed, "did not start")
    check(BlockedPress.micFailure(notResponding: true, keyDown: false) == nil, "no key down: silent")
    check(BlockedPress.micFailure(notResponding: false, keyDown: false) == nil, "no key down: silent")
    check(!BlockedPress.shows(.micStartFailed, last: (.micStartFailed, "m"), onScreen: "m"), "pressed again: not again")
    check(BlockedPress.shows(.micNotResponding, last: (.micStartFailed, "m"), onScreen: "m"), "now it is stuck: shown")
    for chinese in [true, false] {
        check(BlockedPress.message(.micStartFailed, chinese: chinese).contains(L10n.text(.micMenu, chinese: chinese)), "names the menu")
    }

    // One message for a double-tap, even if the percent moved in between.
    let shown = (reason: BlockedPress.Reason.downloading(percent: 79), text: "79")
    check(BlockedPress.shows(.downloading(percent: 79), last: nil, onScreen: nil), "first press")
    check(!BlockedPress.shows(.downloading(percent: 80), last: shown, onScreen: "79"), "still up: not again")
    check(BlockedPress.shows(.downloading(percent: 80), last: shown, onScreen: nil), "gone: a new press shows it")
    check(BlockedPress.shows(.downloading(percent: 80), last: shown, onScreen: "other"), "replaced by another message: shown")
    check(BlockedPress.shows(.loading, last: shown, onScreen: "79"), "the reason changed: shown")
    check(!BlockedPress.shows(.downloadRetry(seconds: 8), last: (.downloadRetry(seconds: 9), "9"), onScreen: "9"), "countdown moved: not again")
}

// The floating message while the model loads (LoadingNotice).
do {
    typealias State = LoadingNotice.State
    func text(_ change: (inout State) -> Void, chinese: Bool = true) -> String? {
        var state = State(started: true)
        change(&state)
        return LoadingNotice.text(state, chinese: chinese)
    }
    check(text { _ in } == "正在加载模型，请稍候", "launch zh")
    check(text({ _ in }, chinese: false) == "Loading the model, please wait", "launch en")
    check(text { $0.switchingTo = "1.7B" } == "正在加载 1.7B 模型，请稍候", "switch zh")
    check(text({ $0.switchingTo = "1.7B" }, chinese: false) == "Loading the 1.7B model, please wait", "switch en")
    check(text { $0.restarting = true } == L10n.text(.serviceRestarting, chinese: true), "crash: the existing text")
    check(text { $0.restarting = true; $0.switchingTo = "0.6B" } == "正在加载 0.6B 模型，请稍候", "switched during the restart")
    check(text { $0.press.microphoneMissing = true } != nil, "loading goes on without the Microphone")
    check(text { $0.press.switchWaiting = true; $0.press.downloadPercent = 5 } != nil, "waiting for a download to stop")
    let ends: [(String, (inout State) -> Void)] = [
        ("not started", { $0.started = false }), ("ready", { $0.press.ready = true }),
        ("ready, no Microphone", { $0.press.ready = true; $0.press.microphoneMissing = true }),
        ("load failed or timed out", { $0.press.workerExited = true }),
        ("model damaged", { $0.press.workerExited = true; $0.press.modelDamaged = true }),
        ("app incomplete", { $0.press.appIncomplete = true }),
        ("repair waits", { $0.press.repairQueued = true; $0.press.switchWaiting = true }),
        ("downloading", { $0.press.downloadPercent = 0 }), ("download failed", { $0.press.retrySeconds = 9 }),
        ("download cancelled", { $0.press.downloadCancelled = true }), ("disk full", { $0.press.diskFull = true }),
        ("relaunching", { $0.press.relaunching = true }), ("first-launch alert", { $0.dialogOpen = true }),
        ("download window", { $0.downloadWindowOpen = true }),
    ]
    for (name, change) in ends {
        check(text(change) == nil, "no message: \(name)")
        check(text { $0.restarting = true; $0.switchingTo = "1.7B"; change(&$0) } == nil, "no message, switch or restart: \(name)")
    }

    typealias Loaded = LoadingNotice.Loaded
    func after(_ loaded: Loaded, chinese: Bool = true) -> String? { LoadingNotice.afterLoading(loaded, chinese: chinese) }
    check(after(Loaded(usable: true)) == "可以用了，按住右 ⌘ 说话", "ready zh")
    check(after(Loaded(usable: true), chinese: false) == "Ready. Hold Right ⌘ to speak", "ready en")
    check(after(Loaded(usable: false)) == nil, "a permission is missing: not ready")
    check(after(Loaded(usable: true, windowOpen: true)) == nil, "a window is up")
    check(after(Loaded(switchedTo: "1.7B", usable: false)) == "已切换到 1.7B", "switched")
    let restarted = L10n.text(.serviceRestarted, chinese: true)
    check(after(Loaded(restarted: true, usable: true)) == restarted, "restarted")
    check(after(Loaded(restarted: true, usable: false)) == nil, "restarted, not usable")
    check(after(Loaded(restarted: true, userAffected: true, usable: false)) == restarted, "restarted, as promised")
}

// The floating messages themselves: ToastPresenter as the app runs it, with
// a clock the test moves and the panel replaced by a log.
final class ToastBench {
    var now: TimeInterval = 100
    var log: [String] = []
    private var jobs: [(at: TimeInterval, work: DispatchWorkItem)] = []
    private(set) lazy var toast = ToastPresenter(
        clock: { [unowned self] in now },
        schedule: { [unowned self] delay, work in jobs.append((now + delay, work)) },
        render: { [unowned self] in log.append($0 ?? "-") })
    /// Let time pass, running what was scheduled on the way.
    func pass(_ seconds: TimeInterval) {
        let end = now + seconds
        while true {
            jobs.removeAll { $0.work.isCancelled }
            guard let next = jobs.indices.min(by: { jobs[$0].at < jobs[$1].at }), jobs[next].at <= end else { break }
            let job = jobs.remove(at: next)
            now = max(now, job.at)
            job.work.perform()
        }
        now = end
    }
}
do {
    func bench(_ label: String, _ expected: [String], _ run: (ToastBench) -> Void, line: Int = #line) {
        let bench = ToastBench()
        run(bench)
        check(bench.log == expected, "\(label): \(bench.log)", line: line)
    }
    bench("a shown message ends by itself", ["a"]) { $0.toast.show("a"); $0.pass(2.4) }
    bench("a shown message ends by itself", ["a", "-"]) { $0.toast.show("a"); $0.pass(2.6) }
    bench("a message replaces another, with its own time", ["a", "b"]) {
        $0.toast.show("a"); $0.pass(2); $0.toast.show("b"); $0.pass(2.4)
    }
    bench("held: stays, however often it is confirmed", ["load"]) {
        for _ in 0..<100 { $0.toast.hold("load"); $0.pass(1.5) }
    }
    bench("a check that goes on to a download never shows", []) {
        $0.toast.hold("load"); $0.pass(0.05); $0.toast.release(atOnce: false); $0.pass(10)
    }
    bench("released: gone, and stays gone", ["load", "-"]) {
        $0.toast.hold("load"); $0.pass(5); $0.toast.release(atOnce: false); $0.pass(60)
        check($0.toast.current == nil, "nothing left")
    }
    bench("released early: readable first", ["load"]) {
        $0.toast.hold("load"); $0.pass(0.5); $0.toast.release(atOnce: false); $0.pass(0.6)
    }
    bench("then gone", ["load", "-"]) {
        $0.toast.hold("load"); $0.pass(0.5); $0.toast.release(atOnce: false); $0.pass(0.7)
    }
    bench("a window took over: at once", ["load", "-"]) {
        $0.toast.hold("load"); $0.pass(0.2); $0.toast.release(atOnce: true)
    }
    bench("a window took over while it lingers", ["load", "-"]) {
        $0.toast.hold("load"); $0.pass(0.2); $0.toast.release(atOnce: false); $0.toast.release(atOnce: true)
    }
    bench("quitting", ["load", "-"]) { $0.toast.hold("load"); $0.pass(1); $0.toast.clear(); $0.pass(60) }

    // Ready after 0.5 s: loading is readable, then ready, then nothing.
    bench("ready", ["load"]) {
        $0.toast.hold("load"); $0.pass(0.5); $0.toast.announce("ready"); $0.toast.release(atOnce: false); $0.pass(0.6)
    }
    bench("ready", ["load", "ready"]) {
        $0.toast.hold("load"); $0.pass(0.5); $0.toast.announce("ready"); $0.toast.release(atOnce: false); $0.pass(3)
    }
    bench("ready", ["load", "ready", "-"]) {
        $0.toast.hold("load"); $0.pass(0.5); $0.toast.announce("ready"); $0.toast.release(atOnce: false); $0.pass(60)
    }
    bench("ready after a long load: no gap", ["load", "ready"]) {
        $0.toast.hold("load"); $0.pass(9); $0.toast.announce("ready"); $0.toast.release(atOnce: false)
    }
    // A recording starts.
    bench("recording while ready is up", ["load", "ready", "-"]) {
        $0.toast.hold("load"); $0.pass(9); $0.toast.announce("ready"); $0.toast.release(atOnce: false)
        $0.pass(0.3); $0.toast.makeWay(); $0.pass(60)
    }
    bench("recording before ready is up", ["load", "-"]) {
        $0.toast.hold("load"); $0.pass(0.5); $0.toast.announce("ready"); $0.toast.release(atOnce: false)
        $0.toast.makeWay(); $0.pass(60)
    }
    bench("a recording leaves other messages alone", ["a"]) { $0.toast.show("a"); $0.toast.makeWay(); $0.pass(2) }

    // Another message while loading.
    bench("covered", ["load", "mic"]) { $0.toast.hold("load"); $0.pass(1); $0.toast.show("mic"); $0.toast.hold("load"); $0.pass(2.4) }
    bench("covered, then back", ["load", "mic", "load"]) { $0.toast.hold("load"); $0.pass(1); $0.toast.show("mic"); $0.pass(60) }
    bench("loaded while covered: not back", ["load", "mic", "ready", "-"]) {
        $0.toast.hold("load"); $0.pass(1); $0.toast.show("mic"); $0.pass(0.5)
        $0.toast.announce("ready"); $0.toast.release(atOnce: false); $0.pass(60)
    }
    bench("failed while covered: not back", ["load", "mic", "-"]) {
        $0.toast.hold("load"); $0.pass(1); $0.toast.show("mic"); $0.toast.release(atOnce: false); $0.pass(60)
    }
    // Going back to the model before.
    bench("switch failed", ["load 1.7B", "failed", "load 0.6B", "ready", "-"]) {
        $0.toast.hold("load 1.7B"); $0.pass(3)
        $0.toast.show("failed"); $0.toast.hold("load 0.6B"); $0.pass(4)
        $0.toast.announce("ready"); $0.toast.release(atOnce: false); $0.pass(60)
    }
    bench("loading again: ready is over", ["ready", "load"]) {
        $0.toast.announce("ready"); $0.pass(0.1); $0.toast.hold("load"); $0.pass(60)
    }
    // A press while loading.
    bench("a press repeats nothing", ["load"]) {
        $0.toast.hold("load"); $0.pass(1)
        for _ in 0..<5 { check($0.toast.answerWithHeld(), "answered"); $0.pass(0.1) }
    }
    bench("a press right after launch: shown now", ["load"]) { $0.toast.hold("load"); check($0.toast.answerWithHeld(), "answered") }
    bench("nothing held: the press message is needed", []) { check(!$0.toast.answerWithHeld(), "not answered") }

    // The whole way from the app's state to the screen, for every ending.
    let endings: [(inout LoadingNotice.State) -> Void] = [
        { $0.press.ready = true }, { $0.press.workerExited = true }, { $0.press.modelDamaged = true },
        { $0.press.repairQueued = true }, { $0.press.downloadPercent = 0 }, { $0.press.relaunching = true },
        { $0.downloadWindowOpen = true }, { $0.press.appIncomplete = true },
    ]
    for (index, end) in endings.enumerated() {
        let bench = ToastBench()
        var state = LoadingNotice.State(started: true)
        func update() {
            if let text = LoadingNotice.text(state, chinese: true) { bench.toast.hold(text) }
            else { bench.toast.release(atOnce: LoadingNotice.takenOver(state)) }
        }
        update(); bench.pass(0.6)
        check(bench.toast.current == "正在加载模型，请稍候", "up while loading")
        end(&state)
        update(); bench.pass(1.1)
        check(bench.toast.current == nil && bench.log.last == "-", "ending \(index) takes it down")
    }

    // The app's own clock and main queue.
    var log: [String] = []
    let live = ToastPresenter { log.append($0 ?? "-") }
    live.hold("load")
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    live.announce("ready"); live.release(atOnce: false)
    check(log == ["load"], "live: loading first \(log)")
    RunLoop.main.run(until: Date().addingTimeInterval(1.2))
    check(log == ["load", "ready"], "live: then ready \(log)")
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))
    check(log == ["load", "ready", "-"], "live: then nothing \(log)")
}

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
