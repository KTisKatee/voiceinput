#!/usr/bin/env python3
"""List bundle Mach-O paths, deepest first, as NUL-separated bytes."""
import os
from pathlib import Path
import sys

MAGIC = {
    b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
}


def machos(root):
    files = (Path(base) / name for base, _, names in os.walk(root) for name in names)
    for path in sorted(files, key=lambda p: (-len(p.parts), str(p))):
        if path.is_symlink():
            continue
        with path.open("rb") as stream:
            if stream.read(4) in MAGIC:
                yield path


if __name__ == "__main__":
    for item in machos(Path(sys.argv[1])):
        sys.stdout.buffer.write(os.fsencode(item) + b"\0")
