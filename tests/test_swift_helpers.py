"""Compile and run native/tests/helpers against the app's Foundation-only helpers
(Recordings.swift, StartupPolicy.swift, ToastQueue.swift, L10n.swift,
MicStart.swift, RequestWriter.swift, ModelDownloader.swift).

`swift test` needs Xcode's test runner, so the Swift checks are a plain
executable that exits non-zero when a check fails.
"""
import json
import os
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
               NATIVE / "Sources/VoiceInput/ToastQueue.swift",
               NATIVE / "Sources/VoiceInput/L10n.swift",
               NATIVE / "Sources/VoiceInput/MicStart.swift",
               NATIVE / "Sources/VoiceInput/RequestWriter.swift",
               NATIVE / "Sources/VoiceInput/ModelDownloader.swift",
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


@pytest.mark.skipif(shutil.which("swiftc") is None, reason="swiftc not installed")
def test_daemon_ignores_ready_after_kill(tmp_path):
    """Daemon.swift with shell scripts as its worker: a "ready" that arrives
    after the load timeout killed the worker does not count, an answer does."""
    binary = tmp_path / "daemon-check"
    names = ["Daemon", "Recordings", "RequestWriter", "StartupPolicy", "L10n", "ModelDownloader"]
    build = subprocess.run(
        ["swiftc", "-O", "-module-cache-path", str(NATIVE / ".build/clang-module-cache"), "-o", str(binary),
         *[str(NATIVE / f"Sources/VoiceInput/{name}.swift") for name in names],
         str(NATIVE / "tests/daemon_helpers/main.swift")], capture_output=True, text=True)
    assert build.returncode == 0, build.stderr
    work = tmp_path / "work"
    work.mkdir()
    run = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=60,
                         env={**os.environ, "VOICEINPUT_FAILED_DIR": str(tmp_path / "failed")})
    assert run.returncode == 0, run.stdout + run.stderr
    assert "checks passed" in run.stdout


def test_repair_cancel_and_mic_wiring():
    """main.swift uses the checked decisions: one damaged-model mark
    everywhere, a cancel before the result, a message for a failed mic."""
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()
    assert "ModelLocator.existing(" not in src.replace(
        "let directory = ModelLocator.existing(resources: resources, manifest: manifest)", "")
    assert "damaged: damaged)" in src and "damaged: damagedModels.contains(name))" in src
    assert "let repair = damagedModels.contains(name)" in src
    assert src.count("damagedModels.downloadEnded(") == 1
    assert "ModelHandover.Ended(result, cancelled: downloader.isCancelled)" in src
    assert "if automatic && !ModelHandover.retriesAutomatically(" in src
    failed = src[src.index("private func micStartFailed("):]
    failed = failed[:failed.index("\n    }\n")]
    assert "BlockedPress.micFailure(notResponding: notResponding, keyDown: keyDown)" in failed
    assert "showBlockedPress(reason)" in failed and "Toast" not in failed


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


def test_blocked_press_wiring():
    """A press that cannot record goes through BlockedPress to the floating
    message; with no reason it goes on to record, message up or not."""
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()
    press = src[src.index("private func handlePress()"):src.index("case .ptt:\n            break  // cannot re-press")]
    assert "if let reason = BlockedPress.reason(blockedPressState) {" in press
    assert press.index("showBlockedPress(reason)") < press.index("startPTT()")
    assert "Toast" not in press and "flashStatusText" not in press
    # The floating message never takes the focus or the clicks.
    toast = (NATIVE / "Sources/VoiceInput/Toast.swift").read_text()
    assert ".nonactivatingPanel" in toast and "ignoresMouseEvents = true" in toast
    assert "orderFrontRegardless()" in toast
    assert "makeKey" not in toast and "NSApp.activate" not in toast


def test_loading_toast_wiring():
    """The held "loading" message follows the state: updated with every status
    line, and by what changes without one; only updateLoadingToast holds or
    releases it. A recording and quitting clear the way."""
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()

    def body(start):
        text = src[src.index(start):]
        return text[:text.index("\n    }\n")]
    assert "updateLoadingToast()" in body("private func updateDisplayedStatus()")
    assert "updateLoadingToast()" in body("private func relaunch(tried:")
    assert "window.onHide = { [weak self] in self?.updateLoadingToast() }" in src
    update = body("private func updateLoadingToast()")
    assert src.count("Toast.shared.hold(") == src.count("Toast.shared.release(") == 1
    assert "Toast.shared.hold(text)" in update and "Toast.shared.release(" in update
    ready = src[src.index("target.onReady = "):src.index("target.onText = ")]
    assert ready.index("self.announceLoaded()") < ready.index("self.setStatus(.ready)")
    assert ready.index("self.announceLoaded()") < ready.index("self.selectedModelLoaded()")
    assert "missingPermissions.isEmpty" in body("private func announceLoaded()")
    assert "Toast.shared.makeWay()" in body("private func startPTT()")
    assert "Toast.shared.close()" in body("func applicationWillTerminate(")


def test_model_handover_wiring():
    """Choosing a model that needs a download leaves the worker alone; only
    switchTo replaces it, and a new model that does not load goes back."""
    src = (NATIVE / "Sources/VoiceInput/main.swift").read_text()

    def body(start):
        text = src[src.index(start):]
        return text[:text.index("\n    }\n")]
    choose = body("@objc private func selectModel(")
    download = choose[choose.index("case .downloadThenSwitch:"):choose.index("case .reload, .switchNow:")]
    for call in ("switchModel()", "switchTo(", "retireDaemon()", "ready = false", "selectedModel = "):
        assert call not in download, call
    take_over = body("private func switchToPendingWhenIdle()")
    assert take_over.index("ModelHandover.mayTakeOver(") < take_over.index("switchTo(name)")
    # Before the crash handling, and wherever the model is found missing.
    exit_handler = src[src.index("target.onExit = { [weak self, weak target]"):]
    assert exit_handler.index("goBackToPreviousModel()") < exit_handler.index("let restart = wasReady")
    assert body("private func prepareDaemon()").count("goBackToPreviousModel()") == 2
    # The choice is saved in one place (and by the first-launch dialog).
    assert src.count("forKey: ModelChoice.defaultsKey)") == 4
    assert "saveModelChoice()" in body("private func selectedModelLoaded()")
    assert "stopRetryTimer()" in body("private func clearPendingModel()")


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


def _copy_tools(root):
    tools = root / "native" / "tools"
    tools.mkdir(parents=True)
    for name in ("prefix_map_flags.sh", "swift_build.sh"):
        shutil.copy2(NATIVE / "tools" / name, tools / name)
    return root / "native"


def _fake_swift(tmp_path):
    """A `swift` on PATH that records its arguments, one per line."""
    bin_dir = tmp_path / "fake-bin"
    bin_dir.mkdir()
    log = tmp_path / "swift-args.txt"
    script = bin_dir / "swift"
    script.write_text(f'#!/bin/bash\nprintf "%s\\n" "$@" > "{log}"\n')
    script.chmod(0o755)
    return bin_dir, log


def test_prefix_map_flags_keep_paths_with_spaces(tmp_path):
    """One flag per line; a native/ path with spaces stays one argument all
    the way into swift build."""
    native = _copy_tools(tmp_path / "with space")
    flags = subprocess.run(["bash", str(native / "tools/prefix_map_flags.sh")],
                           capture_output=True, text=True, check=True).stdout.splitlines()
    assert flags == ["-Xswiftc", "-file-prefix-map", "-Xswiftc", f"{native}=.",
                     "-Xcc", f"-ffile-prefix-map={native}=.", "-Xcxx", f"-ffile-prefix-map={native}=."]
    bin_dir, log = _fake_swift(tmp_path)
    run = subprocess.run(["bash", str(native / "tools/swift_build.sh"), "--product", "VoiceInput"],
                         capture_output=True, text=True, env={"PATH": f"{bin_dir}:/usr/bin:/bin"})
    assert run.returncode == 0, run.stderr
    args = log.read_text().splitlines()
    assert args[:6] == ["build", "--build-system", "swiftbuild", "-c", "release", "-j"]
    assert args[7:15] == flags and args[15:] == ["--product", "VoiceInput"]


def test_swift_build_stops_when_flags_fail(tmp_path):
    """A path the prefix map cannot carry ('=' splits old=new): the flag
    script fails and swift build is never run without the flags."""
    native = _copy_tools(tmp_path / "a=b")
    bin_dir, log = _fake_swift(tmp_path)
    flags = subprocess.run(["bash", str(native / "tools/prefix_map_flags.sh")], capture_output=True, text=True)
    assert flags.returncode != 0 and flags.stdout == ""
    run = subprocess.run(["bash", str(native / "tools/swift_build.sh"), "--product", "VoiceInput"],
                         capture_output=True, text=True, env={"PATH": f"{bin_dir}:/usr/bin:/bin"})
    assert run.returncode != 0
    assert not log.exists(), "swift build ran without the prefix-map flags"
    # The build scripts go through swift_build.sh, not $(prefix_map_flags.sh).
    for script in ("make_app.sh", "make_standalone.sh"):
        text = (NATIVE / script).read_text()
        assert "tools/swift_build.sh\" --product VoiceInput" in text and "$(bash" not in text, script


def _program_with(path, *strings):
    """An executable at `path` whose __cstring section holds `strings`."""
    prints = "".join(f'puts("{text}");' for text in ("before", *strings, "after"))
    subprocess.run(["clang", "-x", "c", "-", "-o", str(path)], check=True, text=True,
                   input=f"#include <stdio.h>\nint main(void) {{ {prints} return 0; }}\n")
    return path


@pytest.mark.skipif(shutil.which("clang") is None, reason="clang not installed")
def test_redact_build_paths_checks_the_whole_string(tmp_path):
    """--expect 0 (make_standalone.sh) refuses any build path. With
    --expect 1 the path is patched only if it is exactly the Hub bundle path
    as a whole C string; another one is refused and the file is left as it
    was."""
    script = NATIVE / "tools/redact_build_paths.py"
    build = "/opt/build machine/.build"
    hub = f"{build}/arm64-apple-macosx/release/swift-transformers_Hub.bundle"

    def redact(binary, expect):
        return subprocess.run(["/usr/bin/python3", str(script), "--expect", str(expect), str(binary), build],
                              capture_output=True, text=True)

    clean = _program_with(tmp_path / "clean")
    assert redact(clean, 0).returncode == 0
    good = _program_with(tmp_path / "good", hub)
    before = good.read_bytes()
    refused = redact(good, 0)
    assert refused.returncode != 0 and "expected 0 build path(s)" in refused.stderr
    assert good.read_bytes() == before
    ok = redact(good, 1)
    assert ok.returncode == 0, ok.stderr
    assert build.encode() + b"/" not in good.read_bytes()
    bad = _program_with(tmp_path / "bad", hub + ".other")
    before = bad.read_bytes()
    refused = redact(bad, 1)
    assert refused.returncode != 0 and "not the expected string" in refused.stderr
    assert bad.read_bytes() == before


RELEASE_BIN = NATIVE / ".build/release/VoiceInput"


@pytest.mark.skipif(not RELEASE_BIN.is_file(), reason="VoiceInput not built")
def test_release_binary_has_no_build_path(tmp_path):
    """As make_standalone.sh packs it: stripped (debug symbols hold object
    paths), then checked with --expect 0."""
    binary = tmp_path / "VoiceInput"
    shutil.copy2(RELEASE_BIN, binary)
    subprocess.run(["strip", "-S", str(binary)], check=True)
    run = subprocess.run(["/usr/bin/python3", str(NATIVE / "tools/redact_build_paths.py"), "--expect", "0",
                          str(binary), str(NATIVE / ".build")], capture_output=True, text=True)
    assert run.returncode == 0, run.stderr


def _kernel_tree(root):
    """A native/ folder with build_metallib.sh and a small committed
    mlx-swift checkout that Package.resolved pins."""
    tools = root / "native/tools"
    checkout = root / "native/.build/checkouts/mlx-swift"
    kernels = checkout / "Source/Cmlx/mlx-generated/metal"
    (kernels / "sub").mkdir(parents=True)
    tools.mkdir(parents=True)
    shutil.copy2(NATIVE / "tools/build_metallib.sh", tools)
    (kernels / "value.h").write_text("constant float value = 2;\n")
    kernel = '#include "value.h"\nkernel void NAME(device float* x [[buffer(0)]]) { x[0] *= value; }\n'
    (kernels / "one.metal").write_text(kernel.replace("NAME", "one"))
    (kernels / "sub/two.metal").write_text(kernel.replace("NAME", "two"))
    git = ["git", "-C", str(checkout), "-c", "user.name=t", "-c", "user.email=t@example.com",
           "-c", "commit.gpgsign=false"]
    subprocess.run(["git", "init", "-q", str(checkout)], check=True)
    subprocess.run([*git, "add", "."], check=True)
    subprocess.run([*git, "commit", "-q", "-m", "kernels"], check=True)
    revision = subprocess.run([*git, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
    (root / "native/Package.resolved").write_text(json.dumps(
        {"pins": [{"identity": "mlx-swift", "state": {"revision": revision}}]}))
    return root / "vendor/mlx-metal/mlx.metallib", kernels


def _build_metallib(root, *args, path="/usr/bin:/bin"):
    env = {**os.environ, "PATH": path}
    return subprocess.run(["bash", str(root / "native/tools/build_metallib.sh"), *map(str, args)],
                          capture_output=True, text=True, env=env)


def test_build_metallib_without_metal_toolchain(tmp_path):
    """No Metal Toolchain: an error with the install command, for the build
    and for --check, and no fallback to a file that is already there."""
    built, _ = _kernel_tree(tmp_path)
    built.parent.mkdir(parents=True)
    built.write_bytes(b"old")
    fake = tmp_path / "fake-bin"
    fake.mkdir()
    (fake / "xcrun").write_text("#!/bin/bash\necho \"error: cannot execute tool 'metal'\" >&2\nexit 1\n")
    (fake / "xcrun").chmod(0o755)
    for args in ([], ["--check", built]):
        run = _build_metallib(tmp_path, *args, path=f"{fake}:/usr/bin:/bin")
        assert run.returncode != 0
        assert "xcodebuild -downloadComponent MetalToolchain" in run.stderr
    # Both build scripts compile it themselves, before the long Swift build.
    for script in ("make_app.sh", "make_standalone.sh"):
        text = (NATIVE / script).read_text()
        assert "set -e" in text
        assert text.index("tools/build_metallib.sh\"\n") < text.index("tools/swift_build.sh\" --product"), script


HAS_METAL = subprocess.run(["xcrun", "-sdk", "macosx", "metal", "--version"],
                           capture_output=True).returncode == 0 if shutil.which("xcrun") else False


@pytest.mark.skipif(not HAS_METAL, reason="Metal Toolchain not installed")
def test_metallib_check_finds_a_wrong_file(tmp_path):
    """--check accepts what the current sources compile to (built in another
    folder), and refuses a missing file, a changed one, one with another
    deployment target, and one from other sources or another revision."""
    built, kernels = _kernel_tree(tmp_path)
    run = _build_metallib(tmp_path)
    assert run.returncode == 0, run.stderr
    data = built.read_bytes()
    assert data[:4] == b"MTLB" and data[12:15] == bytes([14, 0, 0])
    assert b"two" in data and str(tmp_path).encode() not in data
    good = _build_metallib(tmp_path, "--check", built)
    assert good.returncode == 0, good.stderr

    def refused(path, reason):
        run = _build_metallib(tmp_path, "--check", path)
        return run.returncode != 0 and reason in run.stderr

    assert refused(tmp_path / "none.metallib", "missing")
    changed = tmp_path / "changed.metallib"
    changed.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
    assert refused(changed, "is not what mlx-swift")
    newer = tmp_path / "newer"
    newer_built, _ = _kernel_tree(newer)
    script = newer / "native/tools/build_metallib.sh"
    script.write_text(script.read_text().replace("MACOS_MIN=14.0", "MACOS_MIN=15.0"))
    assert _build_metallib(newer).returncode == 0
    assert newer_built.read_bytes()[12] == 15
    assert refused(newer_built, "is not what mlx-swift")
    (kernels / "value.h").write_text("constant float value = 3;\n")
    assert refused(built, "is not what mlx-swift")
    resolved = tmp_path / "native/Package.resolved"
    resolved.write_text(json.dumps({"pins": [{"identity": "mlx-swift", "state": {"revision": "0" * 40}}]}))
    assert refused(built, "Package.resolved")


def _app_needing(root, library):
    """An app whose executable links @rpath/<library> (a stub, not shipped)."""
    macos = root / "VoiceInput.app/Contents/MacOS"
    macos.mkdir(parents=True)
    stub = root / library
    subprocess.run(["clang", "-arch", "arm64", "-dynamiclib", "-x", "c", "-", "-install_name", f"@rpath/{library}",
                    "-o", str(stub)], input="int stub(void) { return 0; }\n", text=True, check=True)
    subprocess.run(["clang", "-arch", "arm64", "-x", "c", "-", "-x", "none", str(stub), "-Wl,-rpath,/usr/lib/swift",
                    "-Wl,-headerpad_max_install_names", "-o", str(macos / "VoiceInput")],
                   input="int stub(void); int main(void) { return stub(); }\n", text=True, check=True)
    return root / "VoiceInput.app"


@pytest.mark.skipif(shutil.which("clang") is None or shutil.which("swiftc") is None, reason="Xcode not installed")
def test_embed_swift_libs(tmp_path):
    """The toolchain's libswiftCompatibilitySpan.dylib goes into Frameworks,
    arm64 only, with an rpath after /usr/lib/swift; a library the toolchain
    does not have stops the build."""
    def embed(app):
        return subprocess.run(["bash", str(NATIVE / "tools/embed_swift_libs.sh"), str(app)],
                              capture_output=True, text=True)

    name = "libswiftCompatibilitySpan.dylib"
    app = _app_needing(tmp_path / "with space", name)
    run = embed(app)
    assert run.returncode == 0, run.stderr
    library = app / "Contents/Frameworks" / name
    assert subprocess.run(["lipo", "-archs", str(library)], capture_output=True, text=True).stdout.split() == ["arm64"]
    commands = subprocess.run(["otool", "-l", str(app / "Contents/MacOS/VoiceInput")],
                              capture_output=True, text=True).stdout
    rpaths = [line.split()[1] for line in commands.splitlines() if line.strip().startswith("path ")]
    assert rpaths == ["/usr/lib/swift", "@executable_path/../Frameworks"]
    run = embed(_app_needing(tmp_path / "unknown", "libswiftNoSuchLibrary.dylib"))
    assert run.returncode != 0 and "libswiftNoSuchLibrary.dylib" in run.stderr
