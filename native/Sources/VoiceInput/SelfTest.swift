import Foundation

/// `VoiceInput --vi-transcribe [options] <model dir> <language> <wav>...`:
/// drives the same Daemon the app uses (so the same worker process) without
/// UI or permissions, and exits. native/verify_standalone.sh and the tests
/// use it to check that the shipped binary finds its Metal kernels, its
/// model transcribes, and the worker's lifecycle holds. Prints one JSON line
/// per event; exits 1 if anything failed.
///
/// Default run: each WAV as a long-dictation segment (the WAV is left in
/// place), then a copy of the first as push-to-talk (its WAV must be deleted
/// once answered, the text equal to the segment's), then a push-to-talk
/// request for a file that is not a WAV (it must fail with an error and be
/// kept in FailedRecordings, not deleted).
/// Options, run before it:
///   --stop-first         start a worker and stop it at once, before any
///                        request (a permission relaunch right after launch)
///   --switch-from DIR    start a worker on DIR and retire it at once (a model
///                        switch right after launch); the worker for the
///                        main model must not launch before that one exited
///   --abandon            send every segment at once, then abandon all but
///                        the first: the worker must skip at least one
/// Instead of the default run:
///   --expect-load-failure  the worker must end before it is ready
///   --request-timeout S    answer budget S seconds; the first WAV, sent as
///                          push-to-talk, must time out, the worker be
///                          killed and the WAV kept (with --expect-not-kept:
///                          the WAV must be reported as not kept, and still
///                          be where it was, e.g. an unusable
///                          VOICEINPUT_FAILED_DIR)
///   --recycle S            abandoned grace S seconds; the first WAV is sent
///                          as a segment and abandoned once the worker is on
///                          it, the second sent as push-to-talk behind it:
///                          the worker must be replaced (not killed as stuck),
///                          the push-to-talk request answered with text by
///                          the new worker, the segment never delivered
/// FailedRecordings go to VOICEINPUT_FAILED_DIR, or to a fresh temporary
/// folder when that is not set (never the user's).
enum TranscriptionSelfTest {
    static let argument = "--vi-transcribe"

    static func run(_ raw: [String]) -> Never {
        var args = raw
        func flag(_ name: String) -> Bool {
            guard let i = args.firstIndex(of: name) else { return false }
            args.remove(at: i)
            return true
        }
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            let value = args[i + 1]
            args.removeSubrange(i...i + 1)
            return value
        }
        let stopFirst = flag("--stop-first")
        let abandon = flag("--abandon")
        let expectLoadFailure = flag("--expect-load-failure")
        let expectNotKept = flag("--expect-not-kept")
        let recycleGrace = option("--recycle").flatMap(TimeInterval.init)
        let switchFrom = option("--switch-from")
        let requestTimeout = option("--request-timeout").flatMap(TimeInterval.init)
        guard args.count >= 3 else {
            FileHandle.standardError.write(Data(
                "usage: VoiceInput \(argument) [--stop-first] [--switch-from DIR] [--abandon] [--expect-load-failure] [--request-timeout S [--expect-not-kept]] [--recycle S] <model dir> <language> <wav>...\n".utf8))
            exit(2)
        }
        let environment = ProcessInfo.processInfo.environment
        if (environment[FailedRecordings.environmentKey] ?? "").isEmpty {
            let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("voiceinput-selftest-failed-\(getpid())", isDirectory: true)
            setenv(FailedRecordings.environmentKey, folder.path, 1)
            ownedFolder = folder
        }
        let test = Run(model: URL(fileURLWithPath: args[0], isDirectory: true), language: args[1],
                       wavs: Array(args.dropFirst(2)))
        test.abandon = abandon
        test.expectLoadFailure = expectLoadFailure
        test.requestTimeout = requestTimeout
        test.expectNotKept = expectNotKept
        test.recycleGrace = recycleGrace
        test.switchFrom = switchFrom.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if stopFirst { test.stopFirst() } else { test.main() }
        dispatchMain()
    }

    static func emit(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
            fflush(stdout)
        }
    }

    static func fail(_ object: [String: Any]) -> Never {
        var line = object
        line["failed"] = true
        emit(line)
        finish(1)
    }

    /// The temporary FailedRecordings folder this run made, removed at the end.
    private static var ownedFolder: URL?

    static func finish(_ status: Int32) -> Never {
        if let ownedFolder { try? FileManager.default.removeItem(at: ownedFolder) }
        exit(status)
    }

    static func alive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    private final class Run {
        let model: URL
        let language: String
        let wavs: [String]
        var abandon = false
        var expectLoadFailure = false
        var requestTimeout: TimeInterval?
        var expectNotKept = false
        var recycleGrace: TimeInterval?
        var switchFrom: URL?
        private var daemon = Daemon()
        private var retired: Daemon?
        private var texts: [Int: String] = [:]
        private var next = 0
        private var failed = false
        private var sentAt = Date()
        private let pushToTalk = PTTRecordings.newURL(in: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        private let badRecording = PTTRecordings.newURL(in: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))

        init(model: URL, language: String, wavs: [String]) {
            self.model = model
            self.language = language
            self.wavs = wavs
        }

        /// A worker stopped before its first request, as a permission
        /// relaunch right after launch does; then the main run.
        func stopFirst() {
            let first = Daemon()
            var exitedFirst = false
            first.onExit = { _ in exitedFirst = true }
            first.onReady = { TranscriptionSelfTest.fail(["stopFirst": "ready before the stop"]) }
            first.start(resources: DaemonResources(standalone: false, modelDirectory: model))
            let pid = first.workerPID
            first.stop(timeout: 3) { [self] in
                // The exit is handled on main after the process is gone.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [self] in
                    let ok = !TranscriptionSelfTest.alive(pid) && exitedFirst && first.lastExit == .requested
                    TranscriptionSelfTest.emit(["stopFirst": ["pid": Int(pid), "exited": exitedFirst,
                                                              "workerGone": !TranscriptionSelfTest.alive(pid)]])
                    if !ok { TranscriptionSelfTest.fail(["stopFirst": "worker not stopped"]) }
                    main()
                }
            }
        }

        func main() {
            if let switchFrom {
                // A model switch right after launch: the first worker is
                // still loading when it is retired.
                let old = Daemon()
                old.onReady = { TranscriptionSelfTest.fail(["switch": "old worker became ready"]) }
                old.start(resources: DaemonResources(standalone: false, modelDirectory: switchFrom))
                old.retire()
                retired = old
            }
            if let requestTimeout { daemon.budgetOverride = requestTimeout }
            if let recycleGrace { daemon.abandonedGrace = recycleGrace }
            let launched = Date()
            daemon.onReady = { [self] in
                if expectLoadFailure { TranscriptionSelfTest.fail(["ready": true, "expected": "load failure"]) }
                var line: [String: Any] = ["ready": true, "seconds": Date().timeIntervalSince(launched),
                                           "pid": Int(daemon.workerPID)]
                if let old = retired {
                    let gone = !TranscriptionSelfTest.alive(old.workerPID)
                    let order = old.processEndTime.flatMap { exit in daemon.launchTime.map { $0 >= exit } } ?? false
                    line["switch"] = ["oldPid": Int(old.workerPID), "oldGone": gone,
                                      "launchedAfterOldExit": order,
                                      "oldExit": String(describing: old.lastExit)]
                    if !gone || !order || old.lastExit != .requested {
                        TranscriptionSelfTest.fail(line)
                    }
                }
                if recycleGrace != nil && daemon.recycles > 0 {
                    // The replacement worker is ready; its answer comes to onText.
                    TranscriptionSelfTest.emit(["recycledReady": true, "pid": Int(daemon.workerPID)])
                    return
                }
                TranscriptionSelfTest.emit(line)
                if requestTimeout != nil { sendTimingOut() }
                else if recycleGrace != nil { sendRecycling() }
                else { sendSegments() }
            }
            daemon.onSegment = { [self] id, text in
                if recycleGrace != nil { TranscriptionSelfTest.fail(["recycle": "abandoned segment delivered", "id": id]) }
                var line: [String: Any] = ["wav": wavs[id], "seconds": Date().timeIntervalSince(sentAt)]
                if let text { line["text"] = text; texts[id] = text } else { line["error"] = "transcription failed (see log)"; failed = true }
                TranscriptionSelfTest.emit(line)
                if abandon {
                    // Only the first was kept; the rest were skipped.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                        TranscriptionSelfTest.emit(["abandoned": wavs.count - 1, "skipped": daemon.skippedAnswers])
                        if daemon.skippedAnswers < 1 { TranscriptionSelfTest.fail(["abandon": "nothing skipped"]) }
                        sendPushToTalk()
                    }
                    return
                }
                next += 1
                sendSegments()
            }
            daemon.onText = { [self] text in
                if recycleGrace != nil { finishRecycle(text); return }
                let deleted = !FileManager.default.fileExists(atPath: pushToTalk.path)
                let same = text == texts[0]
                TranscriptionSelfTest.emit(["pushToTalk": true, "text": text, "seconds": Date().timeIntervalSince(sentAt),
                                            "wavDeleted": deleted, "sameAsSegment": same])
                if failed || !deleted || !same { TranscriptionSelfTest.fail(["pushToTalk": "mismatch"]) }
                sendBadRecording()
            }
            daemon.onError = { [self] error, _ in
                if recycleGrace != nil { TranscriptionSelfTest.fail(["recycle": "push-to-talk failed", "error": error]) }
                let kept = keptFailed(badRecording)
                TranscriptionSelfTest.emit(["badRecording": true, "error": error, "kept": kept,
                                            "originalGone": !FileManager.default.fileExists(atPath: badRecording.path)])
                if !kept { TranscriptionSelfTest.fail(["badRecording": "not kept"]) }
                daemon.onExit = nil
                let pid = daemon.workerPID
                daemon.stop(timeout: 3) {
                    TranscriptionSelfTest.emit(["stopped": true, "workerGone": !TranscriptionSelfTest.alive(pid)])
                    TranscriptionSelfTest.finish(TranscriptionSelfTest.alive(pid) ? 1 : 0)
                }
            }
            daemon.onExit = { [self] status in
                let reason = String(describing: daemon.lastExit)
                var line: [String: Any] = ["exit": Int(status), "reason": reason, "beforeReady": !daemon.becameReady]
                if expectLoadFailure {
                    if case .loadFailed = daemon.lastExit { TranscriptionSelfTest.emit(line); TranscriptionSelfTest.finish(0) }
                    TranscriptionSelfTest.fail(line)
                }
                if requestTimeout != nil {
                    let tally = daemon.keptAtExit
                    let stillThere = FileManager.default.fileExists(atPath: pushToTalk.path)
                    line["kept"] = keptFailed(pushToTalk)
                    line["keptAtExit"] = tally.saved
                    line["notKeptAtExit"] = tally.notSaved
                    line["wavStillThere"] = stillThere
                    let ok = expectNotKept
                        ? tally == KeepTally(saved: 0, notSaved: 1) && stillThere
                        : tally == KeepTally(saved: 1, notSaved: 0) && keptFailed(pushToTalk)
                    if daemon.lastExit == .timedOut && ok {
                        if expectNotKept { try? FileManager.default.removeItem(at: pushToTalk) }
                        TranscriptionSelfTest.emit(line)
                        TranscriptionSelfTest.finish(0)
                    }
                }
                TranscriptionSelfTest.fail(line)
            }
            daemon.start(resources: DaemonResources(standalone: false, modelDirectory: model))
        }

        private func sendSegments() {
            sentAt = Date()
            if abandon {
                for id in wavs.indices where !daemon.transcribe(wavPath: wavs[id], language: language, id: id) {
                    TranscriptionSelfTest.fail(["wav": wavs[id], "error": "not sent"])
                }
                daemon.abandon(segments: Set(wavs.indices.dropFirst()))
                return
            }
            if next < wavs.count {
                if !daemon.transcribe(wavPath: wavs[next], language: language, id: next) {
                    TranscriptionSelfTest.fail(["wav": wavs[next], "error": "not sent"])
                }
                return
            }
            sendPushToTalk()
        }

        private func sendPushToTalk() {
            sentAt = Date()
            do {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: wavs[0]), to: pushToTalk)
            } catch {
                TranscriptionSelfTest.fail(["error": "cannot copy \(wavs[0]): \(error.localizedDescription)"])
            }
            if case .notSent = daemon.transcribe(wavPath: pushToTalk.path, language: language) {
                TranscriptionSelfTest.fail(["pushToTalk": true, "error": "not sent"])
            }
        }

        /// A push-to-talk file that is not a WAV: an error answer, kept.
        private func sendBadRecording() {
            sentAt = Date()
            do {
                try Data("not a wav".utf8).write(to: badRecording)
            } catch {
                TranscriptionSelfTest.fail(["error": "cannot write \(badRecording.path)"])
            }
            if case .notSent = daemon.transcribe(wavPath: badRecording.path, language: language) {
                TranscriptionSelfTest.fail(["badRecording": true, "error": "not sent"])
            }
        }

        private func sendTimingOut() {
            sentAt = Date()
            do {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: wavs[0]), to: pushToTalk)
            } catch {
                TranscriptionSelfTest.fail(["error": "cannot copy \(wavs[0])"])
            }
            if case .notSent = daemon.transcribe(wavPath: pushToTalk.path, language: language) {
                TranscriptionSelfTest.fail(["pushToTalk": true, "error": "not sent"])
            }
        }

        /// A long segment the worker starts on, abandoned once it runs, and a
        /// push-to-talk request behind it.
        private func sendRecycling() {
            sentAt = Date()
            if !daemon.transcribe(wavPath: wavs[0], language: language, id: 0) {
                TranscriptionSelfTest.fail(["wav": wavs[0], "error": "not sent"])
            }
            let oldPid = daemon.workerPID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                daemon.abandon(segments: [0])
                do {
                    try FileManager.default.copyItem(at: URL(fileURLWithPath: wavs[1]), to: pushToTalk)
                } catch {
                    TranscriptionSelfTest.fail(["error": "cannot copy \(wavs[1])"])
                }
                if case .notSent = daemon.transcribe(wavPath: pushToTalk.path, language: language) {
                    TranscriptionSelfTest.fail(["pushToTalk": true, "error": "not sent"])
                }
                recycleOldPid = oldPid
            }
        }

        private var recycleOldPid: Int32 = 0

        private func finishRecycle(_ text: String) {
            let line: [String: Any] = [
                "recycle": true, "text": text, "seconds": Date().timeIntervalSince(sentAt),
                "recycles": daemon.recycles, "oldPid": Int(recycleOldPid), "newPid": Int(daemon.workerPID),
                "oldGone": !TranscriptionSelfTest.alive(recycleOldPid),
                "wavDeleted": !FileManager.default.fileExists(atPath: pushToTalk.path),
            ]
            TranscriptionSelfTest.emit(line)
            if daemon.recycles != 1 || daemon.workerPID == recycleOldPid || TranscriptionSelfTest.alive(recycleOldPid)
                || text.isEmpty || FileManager.default.fileExists(atPath: pushToTalk.path) {
                TranscriptionSelfTest.fail(["recycle": "unexpected"])
            }
            daemon.onExit = nil
            let pid = daemon.workerPID
            daemon.stop(timeout: 3) {
                TranscriptionSelfTest.emit(["stopped": true, "workerGone": !TranscriptionSelfTest.alive(pid)])
                TranscriptionSelfTest.finish(TranscriptionSelfTest.alive(pid) ? 1 : 0)
            }
        }

        /// The recording was moved into FailedRecordings.
        private func keptFailed(_ url: URL) -> Bool {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: FailedRecordings.directory.path)) ?? []
            return !FileManager.default.fileExists(atPath: url.path)
                && names.contains { $0.hasSuffix(url.lastPathComponent) }
        }
    }
}
