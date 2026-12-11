"""Compile and run native/tests/helpers against the app's Foundation-only helpers
(Recordings.swift, StartupPolicy.swift, L10n.swift, MicStart.swift).

`swift test` needs Xcode's test runner, so the Swift checks are a plain
executable that exits non-zero when a check fails.
"""
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
NATIVE = REPO / "native"


@pytest.mark.skipif(shutil.which("swiftc") is None, reason="swiftc not installed")
def test_recordings_helpers(tmp_path):
    binary = tmp_path / "helpers-check"
    sources = [NATIVE / "Sources/VoiceInput/Recordings.swift",
               NATIVE / "Sources/VoiceInput/StartupPolicy.swift",
               NATIVE / "Sources/VoiceInput/L10n.swift",
               NATIVE / "Sources/VoiceInput/MicStart.swift",
               NATIVE / "tests/helpers/main.swift"]
    build = subprocess.run(
        ["swiftc", "-O", "-module-cache-path", str(NATIVE / ".build/clang-module-cache"),
         "-o", str(binary), *map(str, sources)],
        capture_output=True, text=True)
    assert build.returncode == 0, build.stderr
    work = tmp_path / "temporary"
    work.mkdir()
    run = subprocess.run([str(binary), str(work)], capture_output=True, text=True)
    assert run.returncode == 0, run.stdout + run.stderr
    assert "checks passed" in run.stdout


def test_start_cue_timing_wiring():
    """The start cue waits Tuning.startCueDelay (0.15 s); tap/double-tap
    still use tapMax (0.35 s) and doubleTapWindow (0.4 s)."""
    import re
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()
    assert re.search(r"static let startCueDelay = 0\.15\b", src)
    assert re.search(r"static let tapMax = 0\.35\b", src)
    assert re.search(r"static let doubleTapWindow = 0\.4\b", src)
    assert "StartCue.delay(cueDelay: Tuning.startCueDelay," in src
    assert "cueDelay: Tuning.startCueDelay) {" in src
    assert "StartCue.isTap(heldFor: hold, tapMax: Tuning.tapMax)" in src


def test_mic_start_timeout_wiring():
    """A mic start gets a 2 s watchdog, armed when it begins on the audio
    queue, and a backstop from the dispatch; the menu and the press path never
    call CoreAudio on the main thread (Recorder runs it on its audio queue)."""
    import re
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()
    assert re.search(r"static let micStartTimeout: TimeInterval = 2\.0\b", src)
    assert "self.armMicWatchdog(token: token, after: Tuning.micStartTimeout)" in src
    assert "armMicWatchdog(token: token, after: MicStart.queueBackstopFactor * Tuning.micStartTimeout)" in src
    assert "Timer(timeInterval: interval, repeats: false)" in src
    # Quitting waits briefly for the audio queue; _exit only if it is stuck.
    assert "if !recorder.waitForAudioQueue(timeout: 0.3) { _exit(0) }" in src
    for call in ("Recorder.inputDevices(", "Recorder.builtInMicDeviceID(", "AVAudioEngine(",
                 "AudioObjectGetPropertyData", "recorder.isRunning"):
        assert call not in src, call


def test_mic_stop_takes_audio_after_engine_stops():
    """Push-to-talk and the long-dictation trailing segment take their audio
    on the audio queue after the tap is removed and the engine stopped, under
    the start's watchdog; the tap reads the converter only under the lock."""
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()
    assert src.count("switch micEngine.requestStopAndTake()") == 2
    assert "recorder.stopAndTakeRecording(stop: token," in src
    assert "recorder.stopAndExitLocked(stop: token," in src
    assert src.count("after: MicStart.queueBackstopFactor * Tuning.micStartTimeout)") == 3
    assert "armMicStopWatchdog(token: token, purpose: purpose, after: Tuning.micStartTimeout)" in src
    rec = (NATIVE / "Sources/VoiceInput/Recorder.swift").read_text()
    for job in ("func stopAndTakeRecording(", "func stopAndExitLocked("):
        body = rec[rec.index(job):]
        assert body.index("self.stopEngine()") < body.index("self.claim(stop: stop)"), job
    engine_stop = rec[rec.index("private func stopEngine()"):]
    engine_stop = engine_stop[:engine_stop.index("\n    }\n")]
    assert engine_stop.index("removeTap") < engine_stop.index("engine?.stop()")
    assert "queue.sync { converter = nil }" in engine_stop
    append = rec[rec.index("private func append("):]
    assert append.index("let converter = queue.sync {") < append.index("converter.convert(")
