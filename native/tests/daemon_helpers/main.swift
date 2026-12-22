// Drives Daemon.swift with small shell scripts as the worker, to check the
// order of real process events. tests/test_swift_helpers.py compiles it with
// the app's Foundation-only files; no model and no MLX.
// Argument: an empty directory for the scripts. Exits 1 if a check fails.
import Foundation

/// Stands in for Worker.swift, which needs MLX.
enum TranscriptionWorker { static let argument = "--vi-worker" }

var failures = 0
func check(_ condition: Bool, _ label: String, line: Int = #line) {
    if !condition { failures += 1; print("FAIL line \(line): \(label)") }
}

let work = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

/// Runs a daemon on `script` until its worker has exited; returns the events
/// in the order the app sees them.
func run(_ name: String, _ script: String, readyTimeout: TimeInterval, segment: Int? = nil,
         stopWhenReady: Bool = false) -> (events: [String], daemon: Daemon) {
    let url = work.appendingPathComponent(name)
    try! ("#!/bin/bash\n" + script).write(to: url, atomically: true, encoding: .utf8)
    try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    let daemon = Daemon()
    daemon.workerExecutable = url
    daemon.readyTimeout = readyTimeout
    var events: [String] = []
    var exited = false
    daemon.onReady = {
        events.append("ready")
        if stopWhenReady { daemon.retire() }
    }
    daemon.onSegment = { id, text in events.append("segment \(id) \(text ?? "nil")") }
    daemon.onExit = { _ in events.append("exit"); exited = true }
    daemon.start(resources: DaemonResources(standalone: true, modelDirectory: work))
    if let segment { daemon.transcribe(wavPath: "/nonexistent.wav", language: "zh", id: segment) }
    let deadline = Date().addingTimeInterval(15)
    while !exited && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    return (events, daemon)
}

// The model finishes loading just as the daemon gives up on it: "ready"
// (and an answer) come after the kill, before the exit.
let late = run("late", """
trap 'echo "{\\"ready\\": true}"; echo "{\\"id\\": 7, \\"text\\": \\"hej\\"}"; sleep 0.3; exit 0' TERM
while :; do sleep 0.05; done
""", readyTimeout: 0.5, segment: 7)
check(late.events == ["segment 7 hej", "exit"], "ready after the kill is ignored, the answer is not (\(late.events))")
check(!late.daemon.becameReady, "it never became ready: the app goes back to the previous model")
check(late.daemon.lastExit == .timedOut, "the exit says why (\(String(describing: late.daemon.lastExit)))")

// The same worker in time is ready as usual.
let normal = run("normal", """
echo '{"ready": true}'
trap 'exit 0' TERM
while :; do sleep 0.05; done
""", readyTimeout: 10, stopWhenReady: true)
check(normal.events == ["ready", "exit"], "ready in time (\(normal.events))")
check(normal.daemon.becameReady && normal.daemon.lastExit == .requested, "ready, then stopped on request")

print(failures == 0 ? "checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
