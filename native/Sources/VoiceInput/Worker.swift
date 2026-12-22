import Foundation
import VoiceInputASR

/// `VoiceInput --vi-worker <model dir>`: the transcription worker the app
/// starts as a child process (Daemon). It is the app's own signed
/// executable, so MLX is not shipped twice, but it never touches AppKit: no
/// Dock icon, no menu-bar item, no window, and it asks for no permission (it
/// reads WAV files the app wrote and the model files). The only file in the
/// app target that uses MLX (VoiceInputASR): the menu-bar process never
/// does, so nothing in it can create MLX's Metal device.
///
/// It loads the model, prints {"ready"} (or {"fatal"} and exits 3), then
/// answers one JSON request line from stdin at a time; see Daemon for the
/// protocol. stdout carries only answers: OutputChannel moves file
/// descriptor 1 to stderr before anything else runs, so the loader's
/// progress line cannot get in between. stdin is read on its own thread, so
/// an {"abandon"} line is seen while an earlier request runs and abandoned
/// segments are skipped before they start. At stdin EOF (the app closed it)
/// it answers what is queued and exits; everything it allocated goes with
/// the process. If the app process itself goes away (quit, crash, kill -9),
/// the worker exits at once, even in the middle of loading the model or of
/// an inference: it watches its parent from its first line (watchParent).
enum TranscriptionWorker {
    static let argument = "--vi-worker"

    /// Whether the worker loads the model as soon as it starts and says
    /// "ready" after (true, the current behaviour), or says "ready" at once
    /// and loads the model with its first request (false). Pending a
    /// decision; the app side needs no change either way, but with false a
    /// model that cannot load shows up as failed requests (each WAV kept)
    /// instead of a load failure (no damaged-files check, no repair offer),
    /// and the first request's compute budget includes the load.
    static let loadsModelAtStart = true

    static func run(_ args: [String]) -> Never {
        OutputChannel.claim()
        watchParent()
        // Before any MLX call: MLX looks for its kernels when it first
        // creates the Metal device.
        QwenTranscriber.useBundledMetallib()
        // The app gone: a write fails with EPIPE (then this exits) instead
        // of killing the process mid-write.
        signal(SIGPIPE, SIG_IGN)
        guard let path = args.first, !path.isEmpty else {
            FileHandle.standardError.write(Data("usage: VoiceInput \(argument) <model dir>\n".utf8))
            exit(2)
        }
        let transcriber: QwenTranscriber
        do {
            transcriber = try QwenTranscriber(modelDirectory: URL(fileURLWithPath: path, isDirectory: true))
            if loadsModelAtStart { try transcriber.load() }
        } catch {
            emit(["fatal": error.localizedDescription])
            exit(3)
        }
        guard emit(["ready": true, "loadSeconds": transcriber.loadSeconds]) else { exit(0) }
        let inbox = Inbox()
        let reader = Thread { inbox.readStandardInput() }
        reader.stackSize = 1 << 20
        reader.start()
        while let line = inbox.next() {
            var response: [String: Any]
            let id = line.request?["id"] as? Int
            if line.abandoned {
                response = ["skipped": true]
            } else if let request = line.request, let wav = request["wav"] as? String {
                let language = (request["language"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "zh"
                do {
                    let samples = try WavFile.load(URL(fileURLWithPath: wav))
                    let text = try transcriber.transcribe(samples: samples, language: language,
                                                          context: request["context"] as? String)
                    response = ["text": text]
                } catch {
                    response = ["error": error.localizedDescription]
                }
            } else {
                response = ["error": "bad request"]
            }
            if let id { response["id"] = id }
            guard emit(response) else { exit(0) }
        }
        exit(0)
    }

    /// Parent watch: from here on the parent's exit ends this process at
    /// once, whatever the main thread is doing (loading the model, inside an
    /// inference). Before any work, so a worker is never left running for an
    /// app that is gone. A kqueue NOTE_EXIT source on the parent pid, and a
    /// getppid() check every second for a parent that exited before the
    /// source was set up (then this process was already re-parented).
    private static func watchParent() {
        let parent = getppid()
        if parent <= 1 { _exit(0) }
        let queue = DispatchQueue(label: "voiceinput.worker.parent", qos: .utility)
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: queue)
        source.setEventHandler { _exit(0) }
        source.resume()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler { if getppid() != parent { _exit(0) } }
        timer.resume()
        parentWatch = [source, timer]
    }

    private static var parentWatch: [DispatchSourceProtocol] = []

    /// One JSON line on the answer channel. False when the app is gone.
    @discardableResult
    private static func emit(_ object: [String: Any]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return OutputChannel.write("{\"error\":\"unencodable answer\"}")
        }
        return OutputChannel.write(String(decoding: data, as: UTF8.self))
    }

    /// Request lines read from stdin and not taken yet, in order. An
    /// {"abandon"} line marks the queued requests with those ids; ids not
    /// queued (answered already, or the one running) are not remembered, so
    /// nothing grows over a long run.
    private final class Inbox: @unchecked Sendable {
        struct Line {
            let request: [String: Any]?
            var abandoned = false
        }
        private let condition = NSCondition()
        private var lines: [Line] = []
        private var closed = false

        func readStandardInput() {
            while let text = readLine(strippingNewline: true) {
                if text.trimmingCharacters(in: .whitespaces).isEmpty { continue }
                let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
                condition.lock()
                if let ids = object?["abandon"] as? [Int] {
                    let marked = Set(ids)
                    for index in lines.indices {
                        if let id = lines[index].request?["id"] as? Int, marked.contains(id) { lines[index].abandoned = true }
                    }
                } else {
                    lines.append(Line(request: object))
                    condition.signal()
                }
                condition.unlock()
            }
            condition.lock()
            closed = true
            condition.signal()
            condition.unlock()
        }

        /// The next request, or nil once stdin is closed and all are taken.
        func next() -> Line? {
            condition.lock()
            defer { condition.unlock() }
            while lines.isEmpty && !closed { condition.wait() }
            return lines.isEmpty ? nil : lines.removeFirst()
        }
    }
}
