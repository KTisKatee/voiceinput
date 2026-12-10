#!/usr/bin/env python3
"""Read-only check that the Swift executable contains no author machine paths.

Third-party Mach-O files are deliberately left untouched. The bundle verifier
checks the complete bundle, including third-party files, after packaging.
"""
import os
from pathlib import Path
import sys

binary = Path(sys.argv[1]) / "Contents/MacOS/VoiceInput"
data = binary.read_bytes()
# The builder's login name (if long enough to be meaningful) and any /Users/ path.
user = os.environ.get("USER", "")
needles = [b"/Users/"] + ([user.encode()] if len(user) >= 4 else [])
for needle in needles:
    if needle in data:
        raise SystemExit(f"private path marker {needle!r} in {binary}")
