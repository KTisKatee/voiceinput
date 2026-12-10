"""Compile and run native/tests/helpers against the app's Foundation-only helpers
(Recordings.swift, StartupPolicy.swift).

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
