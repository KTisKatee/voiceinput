"""Swift-side speech recognition (native/Sources/VoiceInputASR).

The fast test compiles the Foundation-only parts (WAV reading, language
names) with swiftc and runs their checks. The slow tests transcribe WAVs made
by native/tests/fixtures/make_fixtures.sh (macOS text-to-speech) with the
built `vi-transcribe` CLI: build it first with

    bash native/tools/swift_build.sh --product vi-transcribe

then compile MLX's Metal kernels with `bash native/tools/build_metallib.sh`,
and point VOICEINPUT_MODEL_DIR at a Qwen3-ASR model (default: models/ in the
checkout). The parity test also needs the Python mlx-audio environment
(requirements.lock) and checks that Swift and Python give the same text.
"""
import json
import re
import os
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
NATIVE = REPO / "native"
CLI = NATIVE / ".build/release/vi-transcribe"
METALLIB = REPO / "vendor/mlx-metal/mlx.metallib"
DEFAULT_MODEL = REPO / "models/Qwen3-ASR-1.7B-MLX-8bit"


def model_dir():
    return Path(os.environ.get("VOICEINPUT_MODEL_DIR") or DEFAULT_MODEL)


# Requests as the app sends them (a language code, optional vocabulary hint).
CASES = [
    {"wav": "zh_meeting.wav", "language": "zh"},
    {"wav": "zh_report.wav", "language": "zh"},
    {"wav": "en_fox.wav", "language": "en"},
    {"wav": "mixed_api.wav", "language": "zh"},
    {"wav": "sv_hej.wav", "language": "sv"},
    {"wav": "en_long.wav", "language": "en"},
    {"wav": "vocab_brand.wav", "language": "en"},
    {"wav": "vocab_brand.wav", "language": "en", "prompt": "Kubrik, Zorblax"},
    {"wav": "silence_1s.wav", "language": "zh"},
    {"wav": "en_fox.wav", "language": "zh"},
]

needs_cli = pytest.mark.skipif(
    not (CLI.is_file() and METALLIB.is_file() and model_dir().is_dir()),
    reason="vi-transcribe not built, metallib not compiled or model missing (see module docstring)")


@pytest.mark.skipif(shutil.which("swiftc") is None, reason="swiftc not installed")
def test_asr_helpers(tmp_path):
    binary = tmp_path / "asr-helpers-check"
    sources = [NATIVE / "Sources/VoiceInputASR/WavFile.swift",
               NATIVE / "Sources/VoiceInputASR/QwenLanguage.swift",
               NATIVE / "Sources/VoiceInputASR/ShadowFolders.swift",
               NATIVE / "tests/asr_helpers/main.swift"]
    build = subprocess.run(
        ["swiftc", "-O", "-module-cache-path", str(NATIVE / ".build/clang-module-cache"),
         "-o", str(binary), *map(str, sources)],
        capture_output=True, text=True)
    assert build.returncode == 0, build.stderr
    run = subprocess.run([str(binary)], capture_output=True, text=True)
    assert run.returncode == 0, run.stdout + run.stderr
    assert "checks passed" in run.stdout


@pytest.fixture(scope="module")
def fixtures(tmp_path_factory):
    out = tmp_path_factory.mktemp("wavs")
    made = subprocess.run(["bash", str(NATIVE / "tests/fixtures/make_fixtures.sh"), str(out)],
                          capture_output=True, text=True)
    if made.returncode:
        pytest.skip(f"could not synthesize fixtures: {made.stderr[-500:]}")
    return out


@pytest.fixture(scope="module")
def swift_results(fixtures, tmp_path_factory):
    # MLX finds mlx.metallib next to the executable, as in the app bundle.
    bin_dir = tmp_path_factory.mktemp("bin")
    shutil.copy2(CLI, bin_dir / "vi-transcribe")
    shutil.copy2(METALLIB, bin_dir / "mlx.metallib")
    cases = bin_dir / "cases.json"
    cases.write_text(json.dumps(CASES))
    run = subprocess.run([str(bin_dir / "vi-transcribe"), "--model", str(model_dir()),
                          "--cases", str(cases), "--wav-dir", str(fixtures)],
                         capture_output=True, text=True, timeout=600)
    assert run.returncode == 0, run.stderr[-2000:]
    return json.loads(run.stdout)["results"]


@pytest.mark.slow
@needs_cli
def test_swift_transcribes_fixtures(swift_results):
    texts = {(r["wav"], r["language"], r.get("prompt")): r["text"] for r in swift_results}
    assert "会议室" in texts[("zh_meeting.wav", "zh", None)]
    assert "quick brown fox" in texts[("en_fox.wav", "en", None)]
    assert "Python" in texts[("mixed_api.wav", "zh", None)]
    assert "skicka" in texts[("sv_hej.wav", "sv", None)]
    # The vocabulary hint (Qwen3-ASR system prompt) steers spelling.
    assert "Kubrik" in texts[("vocab_brand.wav", "en", "Kubrik, Zorblax")]
    assert len(texts[("silence_1s.wav", "zh", None)]) <= 2


@pytest.mark.slow
@needs_cli
def test_swift_matches_python(fixtures, swift_results):
    load_model = pytest.importorskip("mlx_audio.stt.utils").load_model
    from voiceinput.daemon import _load_audio
    model = load_model(str(model_dir()))
    differences = []
    for case, swift in zip(CASES, swift_results):
        kwargs = {"temperature": 0.0, "language": case["language"]}
        if case.get("prompt"):
            kwargs["system_prompt"] = case["prompt"]
        python = (model.generate(_load_audio(fixtures / case["wav"]), **kwargs).text or "").strip()
        if python != swift["text"]:
            differences.append((case, python, swift["text"]))
    assert not differences, differences


# The app binary drives the worker process (VoiceInput --vi-worker) through
# the same Daemon the menu-bar app uses: `VoiceInput --vi-transcribe`.
APP_BIN = NATIVE / ".build/release/VoiceInput"
OTHER_MODEL = {"Qwen3-ASR-1.7B-MLX-8bit": "Qwen3-ASR-0.6B-MLX-8bit",
               "Qwen3-ASR-0.6B-MLX-8bit": "Qwen3-ASR-1.7B-MLX-8bit"}

needs_app_bin = pytest.mark.skipif(
    not (APP_BIN.is_file() and METALLIB.is_file() and model_dir().is_dir()),
    reason="VoiceInput not built (swift build ... --product VoiceInput), metallib or model missing")


def test_mlx_only_in_worker():
    """The menu-bar process never touches MLX: only the worker file imports
    the ASR module, and the worker is dispatched before AppKit starts."""
    app = NATIVE / "Sources/VoiceInput"
    importers = sorted(p.name for p in app.glob("*.swift")
                       if re.search(r"^import (VoiceInputASR|MLX\w*)\b", p.read_text(), re.M))
    assert importers == ["Worker.swift"], importers
    main = (app / "main.swift").read_text()
    worker = main.index("TranscriptionWorker.run(")
    assert worker < main.index("let app = NSApplication.shared")
    assert worker < main.index("TranscriptionSelfTest.run(")
    # The worker sets MLX's kernel path before anything else can use MLX,
    # and its answers go to the claimed stdout only.
    body = (app / "Worker.swift").read_text()
    run = body[body.index("static func run("):]
    assert run.index("OutputChannel.claim()") < run.index("QwenTranscriber.useBundledMetallib()") \
        < run.index("QwenTranscriber(modelDirectory:")
    assert "print(" not in body
    asr = (NATIVE / "Sources/VoiceInputASR/QwenTranscriber.swift").read_text()
    assert "dup2(savedStdout" not in asr


@pytest.fixture()
def app_bin(tmp_path):
    # MLX finds mlx.metallib next to the executable, as vi-transcribe does.
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    shutil.copy2(APP_BIN, bin_dir / "VoiceInput")
    shutil.copy2(METALLIB, bin_dir / "mlx.metallib")
    return bin_dir / "VoiceInput"


def run_selftest(app_bin, tmp_path, *args, timeout=600, failed_dir=None):
    env = {"HOME": str(Path.home()), "PATH": "/usr/bin:/bin",
           "VOICEINPUT_FAILED_DIR": str(failed_dir or tmp_path / "failed")}
    run = subprocess.run([str(app_bin), "--vi-transcribe", *map(str, args)],
                         capture_output=True, text=True, timeout=timeout, env=env)
    lines = [json.loads(line) for line in run.stdout.splitlines()]
    return run, lines


@pytest.mark.slow
@needs_app_bin
def test_worker_switch_and_stop_before_first_use(app_bin, tmp_path, fixtures):
    """A permission relaunch right after launch (stop before any request),
    then a model switch while the first worker still loads: the app process
    survives, the old worker is gone before the new one launches, and the
    new one transcribes."""
    other = model_dir().parent / OTHER_MODEL.get(model_dir().name, model_dir().name)
    if not other.is_dir():
        other = model_dir()
    run, lines = run_selftest(app_bin, tmp_path, "--stop-first", "--switch-from", other,
                              model_dir(), "en", fixtures / "en_fox.wav")
    assert run.returncode == 0, run.stdout + run.stderr[-2000:]
    assert lines[0]["stopFirst"]["workerGone"] is True
    assert lines[1]["switch"]["oldGone"] and lines[1]["switch"]["launchedAfterOldExit"]
    assert "quick brown fox" in lines[2]["text"]
    assert lines[-1] == {"stopped": True, "workerGone": True}
    # The non-WAV push-to-talk request failed and was kept, not deleted.
    bad = next(line for line in lines if line.get("badRecording"))
    assert bad["kept"] and bad["originalGone"]
    assert len(list((tmp_path / "failed").iterdir())) == 1
    # Workers killed while loading leave their load folder; the next
    # worker's load removes it, and a finished one removes its own.
    pids = [lines[0]["stopFirst"]["pid"], lines[1]["switch"]["oldPid"], lines[1]["pid"]]
    temporary = Path(subprocess.run(["getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True,
                                    text=True).stdout.strip())
    left = [p.name for pid in pids for p in temporary.glob(f"voiceinput-model-{pid}-*")]
    assert not left, left


@pytest.mark.slow
@needs_app_bin
def test_worker_skips_abandoned_segments(app_bin, tmp_path, fixtures):
    wavs = [fixtures / name for name in ("en_long.wav", "en_fox.wav", "zh_meeting.wav", "en_fox.wav")]
    run, lines = run_selftest(app_bin, tmp_path, "--abandon", model_dir(), "en", *wavs)
    assert run.returncode == 0, run.stdout + run.stderr[-2000:]
    summary = next(line for line in lines if "abandoned" in line)
    assert summary["skipped"] >= 1


@pytest.mark.slow
@needs_app_bin
def test_worker_hard_timeout_kills_and_keeps_recording(app_bin, tmp_path, fixtures):
    run, lines = run_selftest(app_bin, tmp_path, "--request-timeout", "0.01",
                              model_dir(), "en", fixtures / "en_long.wav")
    assert run.returncode == 0, run.stdout + run.stderr[-2000:]
    assert "timedOut" in lines[-1]["reason"] and lines[-1]["kept"] is True


@pytest.mark.slow
@needs_app_bin
def test_worker_timeout_reports_recording_not_kept(app_bin, tmp_path, fixtures):
    """FailedRecordings cannot be made (a file is in the way): the exit
    reports the recording as not kept (not as kept), and it is still where
    it was."""
    blocker = tmp_path / "blocker"
    blocker.write_text("not a folder")
    run, lines = run_selftest(app_bin, tmp_path, "--request-timeout", "0.01", "--expect-not-kept",
                              model_dir(), "en", fixtures / "en_long.wav", failed_dir=blocker / "failed")
    assert run.returncode == 0, run.stdout + run.stderr[-2000:]
    last = lines[-1]
    assert "timedOut" in last["reason"], last
    assert last["keptAtExit"] == 0 and last["notKeptAtExit"] == 1 and last["wavStillThere"] is True, last


def _long_wav(source, target, seconds):
    """`source` repeated to about `seconds` of audio."""
    import wave
    with wave.open(str(source), "rb") as reader:
        params = reader.getparams()
        frames = reader.readframes(reader.getnframes())
    copies = max(1, int(seconds * params.framerate / max(1, params.nframes)))
    with wave.open(str(target), "wb") as writer:
        writer.setparams(params)
        writer.writeframes(frames * copies)
    return target


@pytest.mark.slow
@needs_app_bin
def test_abandoned_segment_recycles_worker_for_waiting_request(app_bin, tmp_path, fixtures):
    """A long segment is abandoned while the worker is on it and a
    push-to-talk request waits behind it: after the abandoned grace the
    worker is replaced (not killed as stuck, nothing failed), the request is
    sent again to the new worker and answered with text there."""
    long_wav = _long_wav(fixtures / "en_long.wav", tmp_path / "long.wav", 150)
    run, lines = run_selftest(app_bin, tmp_path, "--recycle", "0.2", model_dir(), "en",
                              long_wav, fixtures / "en_fox.wav")
    assert run.returncode == 0, run.stdout + run.stderr[-3000:]
    result = next(line for line in lines if line.get("recycle") is True)
    assert result["recycles"] == 1 and result["oldGone"] is True and result["newPid"] != result["oldPid"], result
    assert "quick brown fox" in result["text"].lower() and result["wavDeleted"] is True, result
    assert any(line.get("recycledReady") for line in lines)
    assert not (tmp_path / "failed").exists() or not list((tmp_path / "failed").iterdir())


def _alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


@pytest.mark.slow
@needs_app_bin
@pytest.mark.parametrize("when", ["loading", "idle"])
def test_worker_exits_when_its_parent_is_killed(app_bin, tmp_path, when):
    """kill -9 of the process that started a worker: the worker exits by
    itself within seconds, while still loading the model or idle after it
    (stdin and stdout stay open here, so only the parent watch can end it;
    `<&0` because bash gives a background job /dev/null as stdin otherwise)."""
    import signal
    import time
    env = {"HOME": str(Path.home()), "PATH": "/usr/bin:/bin", "TMPDIR": os.environ.get("TMPDIR", "/tmp")}
    parent = subprocess.Popen(["/bin/bash", "-c", '"$0" --vi-worker "$1" <&0 & echo $!; wait', str(app_bin), str(model_dir())],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env)
    worker = int(parent.stdout.readline())
    try:
        if when == "idle":
            ready = parent.stdout.readline()
            assert b'"ready"' in ready, ready
        else:
            time.sleep(0.2)
        os.kill(parent.pid, signal.SIGKILL)
        parent.wait(timeout=10)
        deadline = time.time() + 5
        while _alive(worker) and time.time() < deadline:
            time.sleep(0.05)
        gone_after = 5 - max(0.0, deadline - time.time())
        assert not _alive(worker), f"worker {worker} still running 5 s after its parent was killed"
        if when == "loading":
            os.set_blocking(parent.stdout.fileno(), False)
            rest = parent.stdout.read() or b""
            assert b'"ready"' not in rest, "the model finished loading before the kill; not a loading-time test"
        assert gone_after < 3, gone_after
    finally:
        if _alive(worker):
            os.kill(worker, signal.SIGKILL)


@pytest.mark.slow
@needs_app_bin
@pytest.mark.parametrize("damage", ["invalid-json", "wrong-dimension"])
def test_worker_crash_on_bad_model_does_not_kill_app(app_bin, tmp_path, fixtures, damage):
    """A config.json of the right size but wrong content: the worker fails
    (an error, or a trap in model construction); the app process reports
    a load failure and lives on."""
    bad = tmp_path / "model"
    bad.mkdir()
    # APFS clones: real files, as in a model folder, without copying GBs or
    # touching the originals.
    for item in model_dir().iterdir():
        if item.is_file() and not item.is_symlink() and item.name != "config.json" \
                and not item.name.startswith("."):
            if subprocess.run(["cp", "-c", str(item), str(bad / item.name)]).returncode:
                pytest.skip("cannot clone the model files here (APFS clone)")
    config = (model_dir() / "config.json").read_bytes()
    if damage == "invalid-json":
        broken = b"[" + config[1:]
    else:
        broken = re.sub(rb'"encoder_attention_heads": (\d+)',
                        lambda m: b'"encoder_attention_heads": ' + str(int(m.group(1)) - 1).encode(),
                        config, count=1)
    assert len(broken) == len(config) and broken != config
    (bad / "config.json").write_bytes(broken)
    run, lines = run_selftest(app_bin, tmp_path, "--expect-load-failure", bad, "en", fixtures / "en_fox.wav")
    assert run.returncode == 0, run.stdout + run.stderr[-2000:]
    assert lines[-1]["beforeReady"] is True and "loadFailed" in lines[-1]["reason"]
    if damage == "wrong-dimension":
        # Not an error the loader reports: the worker process itself died.
        assert lines[-1]["exit"] != 3, lines
