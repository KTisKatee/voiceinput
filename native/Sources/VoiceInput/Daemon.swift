import Foundation

/// Resource lookup is kept separate from process setup so the development app
/// continues to use the original checkout and its virtual environment.
struct DaemonResources {
    let python: URL
    let workingDirectory: URL
    let appDirectory: URL?
    let modelDirectory: URL?

    func usingModel(_ url: URL) -> DaemonResources {
        DaemonResources(python: python, workingDirectory: workingDirectory,
                        appDirectory: appDirectory, modelDirectory: url)
    }

    static func resolve(resourcePath: String?, projectDir: String,
                        modelName: String? = nil) -> DaemonResources {
        if let path = resourcePath {
            let resources = URL(fileURLWithPath: path, isDirectory: true)
            let python = resources.appendingPathComponent("python/bin/python3.12")
            if FileManager.default.isExecutableFile(atPath: python.path) {
                let manifest = modelName.flatMap { try? ModelLocator.bundledManifest(resources: resources, name: $0) }
                return DaemonResources(
                    python: python,
                    workingDirectory: resources,
                    appDirectory: resources.appendingPathComponent("app", isDirectory: true),
                    modelDirectory: manifest.flatMap { ModelLocator.existing(resources: resources, manifest: $0) })
            }
        }
        let project = URL(fileURLWithPath: projectDir, isDirectory: true)
        return DaemonResources(
            python: project.appendingPathComponent(".venv/bin/python"),
            workingDirectory: project,
            appDirectory: nil,
            modelDirectory: nil)
    }
}

/// Launches the resident Python inference daemon and talks to it over pipes.
/// Requests are JSON lines in, responses JSON lines out — Python does the MLX
/// work, this native app owns every permission-gated resource.
final class Daemon {
    private let process = Process()
    private let toDaemon = Pipe()
    private let fromDaemon = Pipe()
    private let errPipe = Pipe()
    private var buffer = Data()
    // Requests sent and not answered yet; see PendingTranscriptions.
    private var pending = PendingTranscriptions()

    /// True while a request sent to this daemon has not been answered, i.e.
    /// a transcription is still queued or running.
    var hasPendingRequests: Bool { !pending.isEmpty }

    /// True while a push-to-talk request has not been answered yet.
    var hasPendingRecordings: Bool { pending.hasRecordings }

    var onReady: (() -> Void)?
    var onText: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    /// Locked-mode segment result: (id, text). `nil` text means the daemon
    /// answered this id with an error — the segment is skipped, never left
    /// outstanding (spec: error responses carry the id too).
    var onSegment: ((Int, String?) -> Void)?

    func start(resources: DaemonResources) {
        process.executableURL = resources.python
        process.currentDirectoryURL = resources.workingDirectory
        if let appDirectory = resources.appDirectory,
           let modelDirectory = resources.modelDirectory {
            // -I ignores all external Python paths and the user site; -B prevents
            // writes into a read-only app bundle. Pass the app path as an argument
            // because -I deliberately ignores PYTHONPATH.
            process.arguments = ["-I", "-B", "-c",
                "import runpy,sys; sys.path.insert(0,sys.argv[1]); runpy.run_module('voiceinput.daemon',run_name='__main__')",
                appDirectory.path]
            process.environment = [
                "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                "TMPDIR": NSTemporaryDirectory(),
                "PATH": "/usr/bin:/bin",
                "LANG": "en_US.UTF-8",
                "VOICEINPUT_MODEL_DIR": modelDirectory.path,
                "PYTHONDONTWRITEBYTECODE": "1",
                "HF_HUB_OFFLINE": "1",
                "TRANSFORMERS_OFFLINE": "1",
                "HF_HUB_DISABLE_TELEMETRY": "1",
                "TOKENIZERS_PARALLELISM": "false",
            ]
        } else {
            process.arguments = ["-m", "voiceinput.daemon"]
        }
        process.standardInput = toDaemon
        process.standardOutput = fromDaemon
        process.standardError = errPipe

        // On EOF availableData is empty and the handler would otherwise keep
        // firing in a tight loop — unhook it.
        fromDaemon.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.consume(data)
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            if let text = String(data: data, encoding: .utf8),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                NSLog("VoiceInput daemon stderr: %@", text)
            }
        }
        process.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                // No answer will come for what is still queued: drop the
                // push-to-talk WAVs (segment WAVs are the session's to keep).
                if let self { self.pending.daemonExited().forEach(PTTRecordings.remove) }
                self?.onExit?(proc.terminationStatus)
            }
        }
        do {
            try process.run()
        } catch {
            let message = "failed to launch daemon: \(error.localizedDescription)"
            DispatchQueue.main.async { [weak self] in self?.onError?(message) }
        }
    }

    var isRunning: Bool { process.isRunning }

    /// Stop a daemon that is being replaced (model switch). With nothing to
    /// answer (for instance still loading its model) it is terminated right
    /// away, so two model loads never overlap. With a request outstanding,
    /// closing stdin lets it finish that request and exit on its own; a
    /// daemon that has not exited 10 s later is terminated.
    func retire() {
        guard process.isRunning else { return }
        try? toDaemon.fileHandleForWriting.close()
        let process = self.process
        if pending.isEmpty {
            process.terminate()
            return
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
            if process.isRunning { process.terminate() }
        }
    }

    /// Stop the daemon now and call `completion` on the main queue once its
    /// process has exited: SIGTERM, then SIGKILL after `timeout`, then
    /// `completion` regardless after one more second. Used before a relaunch.
    func stop(timeout: TimeInterval, completion: @escaping () -> Void) {
        guard process.isRunning else { completion(); return }
        try? toDaemon.fileHandleForWriting.close()
        let process = self.process
        process.terminate()
        DispatchQueue.global(qos: .utility).async {
            func waitForExit(_ seconds: TimeInterval) -> Bool {
                let deadline = Date().addingTimeInterval(seconds)
                while process.isRunning && Date() < deadline { usleep(50_000) }
                return !process.isRunning
            }
            if !waitForExit(timeout) {
                NSLog("VoiceInput: daemon did not exit after SIGTERM; killing it")
                kill(process.processIdentifier, SIGKILL)
                if !waitForExit(1) { NSLog("VoiceInput: daemon still running after SIGKILL") }
            }
            DispatchQueue.main.async(execute: completion)
        }
    }

    /// Ask the daemon to transcribe a push-to-talk WAV already written to
    /// disk. The WAV is deleted once its answer arrives or the daemon exits.
    /// Returns false when no request was sent (no answer will come); the WAV
    /// is deleted then. Main queue only.
    @discardableResult func transcribe(wavPath: String, language: String) -> Bool {
        let request = ["wav": wavPath, "language": language]
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let line = String(data: data, encoding: .utf8),
              pending.send(recording: wavPath, write: { self.write(line + "\n") }) else {
            PTTRecordings.remove(wavPath)
            return false
        }
        return true
    }

    /// Segment request for locked mode: the daemon echoes `id` back so the
    /// response is matched by id, not by counting. Returns false when no
    /// request was sent: no answer will come for this id. The WAV is the
    /// caller's. Main queue only.
    @discardableResult func transcribe(wavPath: String, language: String, id: Int) -> Bool {
        let request: [String: Any] = ["id": id, "wav": wavPath, "language": language]
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let line = String(data: data, encoding: .utf8) else { return false }
        return pending.send(segment: id, write: { self.write(line + "\n") })
    }

    /// Write one request line. Fails instead of crashing when the daemon has
    /// exited (SIGPIPE is ignored app-wide, so a closed pipe throws EPIPE).
    private func write(_ line: String) -> Bool {
        guard process.isRunning else {
            NSLog("VoiceInput: daemon not running; request not sent")
            return false
        }
        do {
            try toDaemon.fileHandleForWriting.write(contentsOf: Data(line.utf8))
            return true
        } catch {
            NSLog("VoiceInput: request not sent: %@", error.localizedDescription)
            return false
        }
    }

    /// The long-dictation session stopped waiting for these segments
    /// (finalize timeout or abort). They no longer block a model switch, and
    /// an answer that still arrives is dropped here: onSegment never sees it,
    /// so the WAV the session kept stays on disk. Main queue only.
    func abandon(segments ids: Set<Int>) {
        pending.abandon(segments: ids)
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            handle(lineData)
        }
    }

    private func handle(_ lineData: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else { return }
        DispatchQueue.main.async { [weak self] in
            // stdout lines and the exit are queued to main separately, so a
            // line printed just before a crash can arrive after onExit. Only
            // a push-to-talk result is still delivered then (its WAV is
            // already gone); ready, errors and segments are dropped. See
            // PendingTranscriptions.dropsOutput.
            if self?.pending.dropsOutput(object) == true {
                NSLog("VoiceInput: daemon output after its exit ignored (%@)",
                      object["ready"] != nil ? "ready" : object["id"] != nil ? "segment" :
                      object["text"] != nil ? "text" : "error")
                return
            }
            if self?.pending.exited == true {
                NSLog("VoiceInput: push-to-talk result arrived after the daemon exited; delivering it")
            }
            if object["ready"] as? Bool == true { self?.onReady?() }
            else if let id = object["id"] as? Int {
                guard self?.pending.answered(segment: id) == true else {
                    NSLog("VoiceInput: late answer for abandoned segment %d ignored", id)
                    return
                }
                if let text = object["text"] as? String { self?.onSegment?(id, text) }
                else {
                    if let error = object["error"] as? String {
                        NSLog("VoiceInput: segment %d failed: %@", id, error)
                    }
                    self?.onSegment?(id, nil)
                }
            }
            else if let text = object["text"] as? String {
                if let path = self?.pending.answeredRecording() { PTTRecordings.remove(path) }
                self?.onText?(text)
            }
            else if let error = object["error"] as? String {
                // An id-less error answers the oldest push-to-talk request.
                if let path = self?.pending.answeredRecording() { PTTRecordings.remove(path) }
                self?.onError?(error)
            }
        }
    }
}
