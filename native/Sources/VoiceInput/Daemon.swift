import Foundation

/// Where the model is. The standalone app finds its model through its
/// manifests (bundled in full, downloaded in lite); the development build uses
/// the checkout recorded in its Info.plist (VIProjectDir), or
/// VOICEINPUT_MODEL_DIR.
struct DaemonResources {
    /// The app manages its own model files (it has model-manifests/).
    let standalone: Bool
    let modelDirectory: URL?

    func usingModel(_ url: URL) -> DaemonResources {
        DaemonResources(standalone: standalone, modelDirectory: url)
    }

    static let developmentModel = "Qwen3-ASR-1.7B-MLX-8bit"

    static func resolve(resourcePath: String?, projectDir: String,
                        modelName: String? = nil,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> DaemonResources {
        if let path = resourcePath {
            let resources = URL(fileURLWithPath: path, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: resources.appendingPathComponent("model-manifests").path,
                                              isDirectory: &isDirectory), isDirectory.boolValue {
                let manifest = modelName.flatMap { try? ModelLocator.bundledManifest(resources: resources, name: $0) }
                return DaemonResources(
                    standalone: true,
                    modelDirectory: manifest.flatMap { ModelLocator.existing(resources: resources, manifest: $0) })
            }
        }
        if let override = environment["VOICEINPUT_MODEL_DIR"], !override.isEmpty {
            return DaemonResources(standalone: false, modelDirectory: URL(fileURLWithPath: override, isDirectory: true))
        }
        let project = URL(fileURLWithPath: projectDir, isDirectory: true)
        return DaemonResources(
            standalone: false,
            modelDirectory: project.appendingPathComponent("models/\(developmentModel)", isDirectory: true))
    }
}

/// Words to bias recognition toward (names, jargon), passed to Qwen3-ASR as
/// its system prompt, as the Python daemon's `config.VOCABULARY` was. Empty by
/// default; set with `defaults write <bundle id> VIVocabulary -array word ...`.
enum Vocabulary {
    static let defaultsKey = "VIVocabulary"

    static func hint(_ defaults: UserDefaults = .standard) -> String? {
        let words = (defaults.stringArray(forKey: defaultsKey) ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return words.isEmpty ? nil : words.joined(separator: ", ")
    }
}

/// Why a transcription worker ended (Daemon.lastExit).
enum WorkerExit: Equatable {
    /// Asked to (model switch, relaunch, quit).
    case requested
    /// There was no model directory to start with.
    case noModel
    /// It ended before it was ready: the model did not load (an error it
    /// reported, or a crash while loading).
    case loadFailed(String)
    /// It took too long to load or to answer and was killed.
    case timedOut
    /// It printed something that is not an answer and was killed.
    case protocolError
    /// It ended by itself after it was ready (a crash).
    case crashed
}

/// The transcription service: Qwen3-ASR on MLX, in a worker process that is
/// this same executable started as `VoiceInput --vi-worker <model dir>`
/// (TranscriptionWorker, Worker.swift). The app process never touches MLX:
/// a crash or a hang in inference ends only the worker, and the app keeps
/// its recording, hotkey, session and paste state. Requests are JSON lines
/// in, answers JSON lines out, as with the Python daemon of 1.0.x:
///   request  {"wav", "language", "context"?, "id"?}   control {"abandon": [ids]}
///   answer   {"text"} | {"error"} ("id" echoed for segments), {"id", "skipped"}
///            for a segment abandoned before it started, {"ready"} once the
///            model is loaded, {"fatal"} when it cannot load.
/// Push-to-talk answers come first in, first out; segments are matched by id.
/// Lines are written by a RequestWriter off the main thread.
///
/// At most one worker runs in this process at a time (so two models are
/// never loaded together): a launch waits until every earlier worker has
/// exited.
///
/// Time budgets (see RequestClock):
/// - loading: a worker that is not ready `readyTimeout` (180 s) after its
///   launch is killed;
/// - compute: the oldest request someone waits for gets 60 s plus its audio
///   length from when the worker could start on it; past that the worker is
///   killed (the exit keeps the push-to-talk WAVs);
/// - abandoned: a segment the session stopped waiting for may keep the
///   worker busy `abandonedGrace` (5 s) longer. Then the worker is replaced
///   by a fresh one for the same model (recycle) and the requests still
///   wanted are sent to it again, so they are neither failed nor held up.
/// How long the user waits for a long-dictation session to finish is the
/// session's own budget (main.swift Tuning.finalize*), not these.
/// Main queue only.
final class Daemon {
    private enum State { case new, waiting, running, exited }

    /// Workers launched by this process and not yet exited, and launches
    /// waiting for them.
    private static var liveWorkers = 0
    private static var waitingLaunches: [() -> Void] = []

    /// Launch waiting launches one at a time while no worker runs: a launch
    /// that starts a process makes the rest wait for it in turn.
    private static func launchWaiting() {
        while liveWorkers == 0, !waitingLaunches.isEmpty {
            waitingLaunches.removeFirst()()
        }
    }

    /// One worker process and its pipes. A recycle replaces it.
    private final class Worker {
        let process = Process()
        let toWorker = Pipe()
        let fromWorker = Pipe()
        let errPipe = Pipe()
        let writer: RequestWriter
        /// Partial stdout line; touched only by the stdout handler.
        var buffer = Data()
        var ready = false

        init() { writer = RequestWriter(handle: toWorker.fileHandleForWriting) }
    }

    private var worker = Worker()
    /// Workers replaced by a recycle whose process has not exited yet; kept
    /// so their termination is still seen (the live-worker count).
    private var replacedWorkers: [Worker] = []
    /// Bumped when a worker is replaced: output and write failures of an
    /// older one are ignored.
    private var generation = 0
    private var state = State.new
    private var modelDirectory: URL?
    // Requests sent and not answered yet; see PendingTranscriptions.
    private var pending = PendingTranscriptions()
    private var clock = RequestClock()
    /// The same requests with their lines, in order, to send again to a
    /// replacement worker (recycle).
    private var outstanding: [(key: RequestClock.Key, line: [String: Any], budget: TimeInterval)] = []
    private var watchdog: DispatchSourceTimer?
    /// Set when this side ends the worker, so the exit is not taken for a crash.
    private var killReason: WorkerExit?
    private var fatalMessage: String?

    /// Seconds a worker may take from launch to ready (loading the model).
    var readyTimeout: TimeInterval = 180
    /// Tests: a fixed answer budget instead of RequestClock.budget.
    var budgetOverride: TimeInterval?
    /// Seconds an abandoned request may keep the worker busy (see above).
    var abandonedGrace: TimeInterval = 5
    /// The program started as the worker: this executable.
    var workerExecutable: URL? = Bundle.main.executableURL

    /// A worker of this daemon became ready at least once.
    private(set) var becameReady = false
    private(set) var lastExit: WorkerExit?
    /// The current worker process.
    private(set) var workerPID: Int32 = 0
    private(set) var launchTime: Date?
    private(set) var exitTime: Date?
    /// When the last worker process was seen to end (before that is handled).
    private(set) var processEndTime: Date?
    /// Segment answers the worker skipped because they were abandoned first.
    private(set) var skippedAnswers = 0
    /// Workers replaced because an abandoned request kept them busy.
    private(set) var recycles = 0
    /// Push-to-talk recordings still unanswered at the exit, and whether
    /// each could be moved to FailedRecordings.
    private(set) var keptAtExit = KeepTally()

    /// True while a request sent to this daemon has not been answered, i.e.
    /// a transcription is still queued or running.
    var hasPendingRequests: Bool { !pending.isEmpty }

    /// True while a push-to-talk request has not been answered yet.
    var hasPendingRecordings: Bool { pending.hasRecordings }

    var onReady: (() -> Void)?
    var onText: ((String) -> Void)?
    /// A push-to-talk request failed (error answer, or not sent after all);
    /// its WAV was moved to FailedRecordings: where it went, nil if that
    /// failed and the WAV is still where it was.
    var onError: ((String, URL?) -> Void)?
    /// The worker ended (see lastExit for why); nothing more is answered.
    var onExit: ((Int32) -> Void)?

    /// Locked-mode segment result: (id, text). `nil` text means the request
    /// failed: the segment is skipped, never left outstanding. The WAV is
    /// the caller's.
    var onSegment: ((Int, String?) -> Void)?

    /// What became of a push-to-talk request.
    enum Submission: Equatable {
        case sent
        /// No request went out (the worker is gone, or too many are queued):
        /// no answer will come. The WAV was moved to FailedRecordings (where
        /// it went), or could not be (nil).
        case notSent(kept: URL?)
    }

    /// Starts the worker for the model, once no earlier worker of this
    /// process is running. "ready" comes once the model is loaded.
    func start(resources: DaemonResources) {
        guard state == .new else { NSLog("VoiceInput: transcription service already started"); return }
        guard let directory = resources.modelDirectory, workerExecutable != nil else {
            NSLog("VoiceInput: no model directory")
            state = .waiting
            DispatchQueue.main.async { [weak self] in self?.exited(status: 1, reason: .noModel) }
            return
        }
        modelDirectory = directory
        state = .waiting
        prepare(worker)
        launchWhenFree()
    }

    private func launchWhenFree() {
        if Daemon.liveWorkers == 0 {
            launch()
        } else {
            NSLog("VoiceInput: waiting for the previous transcription worker to exit")
            Daemon.waitingLaunches.append { [weak self] in self?.launch() }
        }
    }

    /// Set up the pipes and handlers of a worker not launched yet. Its
    /// output is delivered only while it is the current one.
    private func prepare(_ worker: Worker) {
        guard let directory = modelDirectory, let executable = workerExecutable else { return }
        let process = worker.process
        process.executableURL = executable
        process.arguments = [TranscriptionWorker.argument, directory.path]
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "TMPDIR": NSTemporaryDirectory(),
            "PATH": "/usr/bin:/bin",
            "LANG": "en_US.UTF-8",
        ]
        process.standardInput = worker.toWorker
        process.standardOutput = worker.fromWorker
        process.standardError = worker.errPipe
        let generation = self.generation
        worker.writer.onFailure = { [weak self] key in
            guard let self, self.generation == generation else { return }
            self.requestNotSent(key)
        }
        // On EOF availableData is empty and the handler would otherwise keep
        // firing in a tight loop — unhook it.
        worker.fromWorker.fileHandleForReading.readabilityHandler = { [weak self, weak worker] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            guard let worker else { return }
            self?.consume(data, from: worker, generation: generation)
        }
        worker.errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            if let text = String(data: data, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                NSLog("VoiceInput worker stderr: %@", text)
            }
        }
        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            let signalled = proc.terminationReason == .uncaughtSignal
            DispatchQueue.main.async {
                // Before any waiting launch: its launch time comes after this.
                self?.processEndTime = Date()
                // The process is gone: a worker waiting for it may launch.
                Daemon.liveWorkers -= 1
                Daemon.launchWaiting()
                guard let self else { return }
                if let index = self.replacedWorkers.firstIndex(where: { $0.process === proc }) {
                    self.replacedWorkers.remove(at: index)
                    NSLog("VoiceInput: replaced transcription worker exited (%@ %d)", signalled ? "signal" : "status", status)
                    return
                }
                guard proc === self.worker.process else { return }
                self.workerEnded(status: status, signalled: signalled)
            }
        }
    }

    private func launch() {
        guard state == .waiting else { return }
        do {
            try worker.process.run()
        } catch {
            NSLog("VoiceInput: cannot start the transcription worker: %@", error.localizedDescription)
            exited(status: 1, reason: .crashed)
            return
        }
        Daemon.liveWorkers += 1
        state = .running
        workerPID = worker.process.processIdentifier
        launchTime = Date()
        if watchdog == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in self?.checkDeadlines() }
            timer.resume()
            watchdog = timer
        }
    }

    var isRunning: Bool { state == .waiting || state == .running }

    /// Stop a daemon that is being replaced (model switch). With nothing to
    /// answer (for instance still loading its model) it is terminated right
    /// away, so the next model never loads beside it. With a request
    /// outstanding, closing stdin lets it finish and exit on its own; one
    /// that has not exited 10 s later is killed.
    func retire() {
        switch state {
        case .new, .exited: return
        case .waiting:
            exited(status: 0, reason: .requested)
        case .running:
            killReason = .requested
            worker.writer.close()
            if pending.isEmpty {
                terminate(worker.process)
            } else {
                let process = worker.process
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, self.state == .running else { return }
                    self.terminate(process)
                }
            }
        }
    }

    /// Stop the worker now and call `completion` on the main queue once its
    /// process has exited: SIGTERM, then SIGKILL after `timeout`, then
    /// `completion` regardless after one more second. Used before a relaunch.
    func stop(timeout: TimeInterval, completion: @escaping () -> Void) {
        switch state {
        case .new, .exited:
            completion()
        case .waiting, .running:
            if state == .running {
                killReason = .requested
                worker.writer.close()
                worker.process.terminate()
            } else {
                exited(status: 0, reason: .requested)
            }
            // A worker replaced by a recycle may still be on its way out.
            let processes = ([worker.process] + replacedWorkers.map(\.process)).filter { $0.isRunning }
            for process in processes where process !== worker.process { process.terminate() }
            DispatchQueue.global(qos: .utility).async {
                func waitForExit(_ seconds: TimeInterval) -> Bool {
                    let deadline = Date().addingTimeInterval(seconds)
                    while processes.contains(where: { $0.isRunning }) && Date() < deadline { usleep(20_000) }
                    return !processes.contains { $0.isRunning }
                }
                if !waitForExit(timeout) {
                    NSLog("VoiceInput: transcription worker did not exit after SIGTERM; killing it")
                    for process in processes where process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    if !waitForExit(1) { NSLog("VoiceInput: transcription worker still running after SIGKILL") }
                }
                DispatchQueue.main.async(execute: completion)
            }
        }
    }

    /// The app is quitting: move the push-to-talk WAVs still waiting for
    /// their text into FailedRecordings now (no answer can reach this
    /// process any more), and stop the worker without waiting. No callback
    /// is called after this. Returns what became of those WAVs.
    func shutDownForQuit() -> KeepTally {
        onReady = nil; onText = nil; onError = nil; onSegment = nil; onExit = nil
        guard state == .waiting || state == .running else { return KeepTally() }
        killReason = .requested
        var tally = KeepTally()
        for path in pending.daemonExited() {
            let kept = FailedRecordings.keep(path)
            tally.add(kept)
            NSLog("VoiceInput: quitting with a recording not transcribed yet; %@: %@",
                  kept == nil ? "could not keep it" : "kept", kept?.path ?? path)
        }
        state = .exited
        watchdog?.cancel(); watchdog = nil
        worker.writer.close()
        terminate(worker.process)
        return tally
    }

    /// SIGTERM now, SIGKILL if it is still there 2 s later.
    private func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }

    /// End a worker that is stuck or broken. Its exit is handled as usual.
    private func end(reason: WorkerExit) {
        guard state == .running, killReason == nil else { return }
        NSLog("VoiceInput: ending the transcription worker (%@)", String(describing: reason))
        killReason = reason
        worker.writer.close()
        terminate(worker.process)
    }

    /// Replace the worker by a fresh one for the same model, because a
    /// request nobody waits for any more keeps it busy past abandonedGrace.
    /// The requests still wanted are sent to the new worker in their order
    /// (the old one's output is ignored from now on); the abandoned ones are
    /// dropped. The new worker launches once the old process has exited.
    private func recycle() {
        guard state == .running, killReason == nil else { return }
        recycles += 1
        let old = worker
        replacedWorkers.append(old)
        NSLog("VoiceInput: an abandoned request keeps transcription worker %d busy; replacing it", workerPID)
        generation += 1
        old.writer.onFailure = nil
        old.writer.close()
        terminate(old.process)
        let abandoned = Set(pending.abandoned)
        let resend = outstanding.filter { entry in
            if case .segment(let id) = entry.key { return !abandoned.contains(id) }
            return true
        }
        pending.forgetAbandoned()
        outstanding.removeAll()
        clock.restart()
        worker = Worker()
        state = .waiting
        prepare(worker)
        for entry in resend where !send(entry.line, key: entry.key, budget: entry.budget) {
            requestNotSent(entry.key)
        }
        launchWhenFree()
    }

    private func checkDeadlines() {
        guard state == .running, killReason == nil else { return }
        if !worker.ready, let launchTime, Date().timeIntervalSince(launchTime) > readyTimeout {
            end(reason: .timedOut)
        } else if clock.overdue() {
            end(reason: .timedOut)
        } else if clock.abandonedHeadOverdue(grace: abandonedGrace) {
            recycle()
        }
    }

    /// Ask the worker to transcribe a push-to-talk WAV already written to
    /// disk. The WAV is deleted once its text arrives, and kept
    /// (FailedRecordings) when the request fails or the worker ends first.
    /// Main queue only.
    @discardableResult func transcribe(wavPath: String, language: String) -> Submission {
        let budget = budgetOverride ?? RequestClock.budget(audioSeconds: RequestClock.audioSeconds(wavPath: wavPath))
        let key = RequestClock.Key.recording(wavPath)
        let line = request(wavPath: wavPath, language: language, id: nil)
        guard pending.send(recording: wavPath, write: { self.send(line, key: key, budget: budget) }) else {
            return .notSent(kept: FailedRecordings.keep(wavPath))
        }
        return .sent
    }

    /// Segment request for locked mode: the worker echoes `id` back so the
    /// answer is matched by id, not by counting. Returns false when no
    /// request was sent: no answer will come for this id. The WAV is the
    /// caller's. Main queue only.
    @discardableResult func transcribe(wavPath: String, language: String, id: Int) -> Bool {
        let budget = budgetOverride ?? RequestClock.budget(audioSeconds: RequestClock.audioSeconds(wavPath: wavPath))
        let key = RequestClock.Key.segment(id)
        let line = request(wavPath: wavPath, language: language, id: id)
        return pending.send(segment: id, write: { self.send(line, key: key, budget: budget) })
    }

    private func request(wavPath: String, language: String, id: Int?) -> [String: Any] {
        var request: [String: Any] = ["wav": wavPath, "language": language]
        if let id { request["id"] = id }
        if let context = Vocabulary.hint() { request["context"] = context }
        return request
    }

    /// Queue one request line for the current worker. Before the launch the
    /// line waits in the pipe. False when it was refused (see
    /// RequestWriter.send); a later write failure comes to requestNotSent.
    private func send(_ line: [String: Any], key: RequestClock.Key, budget: TimeInterval) -> Bool {
        guard state == .waiting || (state == .running && killReason == nil) else {
            NSLog("VoiceInput: transcription worker not running; request not sent")
            return false
        }
        guard let data = try? JSONSerialization.data(withJSONObject: line),
              worker.writer.send(data, tag: key) else {
            NSLog("VoiceInput: request not queued for the transcription worker")
            return false
        }
        outstanding.append((key, line, budget))
        clock.sent(key, budget: budget)
        return true
    }

    /// A queued request could not be written (the worker went away): no
    /// answer will come. A push-to-talk WAV is kept and reported like an
    /// error answer; a segment the session still waits for is failed.
    private func requestNotSent(_ key: RequestClock.Key) {
        clock.answered(key)
        if let index = outstanding.firstIndex(where: { $0.key == key }) { outstanding.remove(at: index) }
        switch key {
        case .recording(let path):
            guard pending.failed(recording: path) else { return }
            let kept = FailedRecordings.keep(path)
            NSLog("VoiceInput: push-to-talk request not sent; recording %@: %@",
                  kept == nil ? "could not be kept" : "kept", kept?.path ?? path)
            onError?("request not sent", kept)
        case .segment(let id):
            guard pending.failed(segment: id) else { return }
            NSLog("VoiceInput: segment %d request not sent", id)
            onSegment?(id, nil)
        }
    }

    /// The long-dictation session stopped waiting for these segments
    /// (finalize timeout or abort). They no longer block a model switch; the
    /// worker skips the ones it has not started, an answer that still
    /// arrives is dropped here (onSegment never sees it), and one the worker
    /// is busy with gets abandonedGrace before the worker is replaced.
    /// Main queue only.
    func abandon(segments ids: Set<Int>) {
        pending.abandon(segments: ids)
        clock.abandon(ids.sorted().map { .segment($0) })
        guard !ids.isEmpty, state == .running || state == .waiting, killReason == nil,
              let data = try? JSONSerialization.data(withJSONObject: ["abandon": ids.sorted()]) else { return }
        _ = worker.writer.send(data, tag: nil)
    }

    /// Runs on the stdout handler's thread.
    private func consume(_ data: Data, from worker: Worker, generation: Int) {
        worker.buffer.append(data)
        while let newline = worker.buffer.firstIndex(of: 0x0A) {
            let lineData = worker.buffer.subdata(in: worker.buffer.startIndex..<newline)
            worker.buffer.removeSubrange(worker.buffer.startIndex...newline)
            let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.generation == generation else {
                    NSLog("VoiceInput: output of a replaced transcription worker ignored")
                    return
                }
                guard let object else {
                    // The worker's stdout carries only answers (OutputChannel).
                    NSLog("VoiceInput: unreadable output from the transcription worker: %@",
                          String(decoding: lineData.prefix(200), as: UTF8.self))
                    self.end(reason: .protocolError)
                    return
                }
                self.handle(object)
            }
        }
    }

    private func answered(_ key: RequestClock.Key) {
        clock.answered(key)
        if let index = outstanding.firstIndex(where: { $0.key == key }) { outstanding.remove(at: index) }
    }

    private func handle(_ object: [String: Any]) {
        // stdout lines and the exit are queued to main separately, so a
        // line printed just before a crash can arrive after onExit. Only a
        // push-to-talk result is still delivered then (its WAV is already
        // kept); ready, errors and segments are dropped. See
        // PendingTranscriptions.dropsOutput.
        if pending.dropsOutput(object) {
            NSLog("VoiceInput: transcription worker output after its exit ignored (%@)",
                  object["ready"] != nil ? "ready" : object["id"] != nil ? "segment" :
                  object["text"] != nil ? "text" : "other")
            return
        }
        if pending.exited {
            NSLog("VoiceInput: push-to-talk result arrived after the worker exited; delivering it")
        }
        if let fatal = object["fatal"] as? String {
            NSLog("VoiceInput: the transcription worker could not load the model: %@", fatal)
            fatalMessage = fatal
        } else if object["ready"] as? Bool == true {
            // Loaded just as this side gave up on it (end, retire): it is on
            // its way out, so it never counts as ready.
            guard killReason == nil else {
                NSLog("VoiceInput: ready from a transcription worker being stopped ignored")
                return
            }
            worker.ready = true
            becameReady = true
            clock.becameReady()
            onReady?()
        } else if let id = object["id"] as? Int {
            answered(.segment(id))
            let delivered = pending.answered(segment: id)
            if object["skipped"] as? Bool == true {
                skippedAnswers += 1
                NSLog("VoiceInput: abandoned segment %d skipped by the worker", id)
                return
            }
            guard delivered else {
                NSLog("VoiceInput: late answer for abandoned segment %d ignored", id)
                return
            }
            if let text = object["text"] as? String { onSegment?(id, text) }
            else {
                NSLog("VoiceInput: segment %d failed: %@", id, object["error"] as? String ?? "?")
                onSegment?(id, nil)
            }
        } else if let text = object["text"] as? String {
            if let path = pending.answeredRecording() {
                answered(.recording(path))
                PTTRecordings.remove(path)
            }
            onText?(text)
        } else if let error = object["error"] as? String {
            // An id-less error answers the oldest push-to-talk request.
            var kept: URL?
            if let path = pending.answeredRecording() {
                answered(.recording(path))
                kept = FailedRecordings.keep(path)
                NSLog("VoiceInput: failed recording %@: %@", kept == nil ? "could not be kept" : "kept",
                      kept?.path ?? path)
            }
            onError?(error, kept)
        }
    }

    private func workerEnded(status: Int32, signalled: Bool) {
        NSLog("VoiceInput: transcription worker exited (%@ %d)", signalled ? "signal" : "status", status)
        let reason: WorkerExit
        if let killReason { reason = killReason }
        else if !worker.ready { reason = .loadFailed(fatalMessage ?? "the worker ended while loading the model") }
        else { reason = .crashed }
        exited(status: status, reason: reason)
    }

    /// Nothing more will be answered: keep the push-to-talk WAVs still
    /// waiting (segment WAVs are the session's). Main queue only.
    private func exited(status: Int32, reason: WorkerExit) {
        guard state != .exited else { return }
        state = .exited
        exitTime = Date()
        lastExit = reason
        watchdog?.cancel(); watchdog = nil
        clock.reset()
        outstanding.removeAll()
        worker.writer.close()
        var tally = KeepTally()
        for path in pending.daemonExited() {
            let kept = FailedRecordings.keep(path)
            tally.add(kept)
            NSLog("VoiceInput: unanswered recording %@: %@", kept == nil ? "could not be kept" : "kept", kept?.path ?? path)
        }
        keptAtExit = tally
        onExit?(status)
    }
}
