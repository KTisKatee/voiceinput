#!/usr/bin/env python3
"""Print highest macOS LC_BUILD_VERSION minos in the bundle; reject unknown Mach-O.

Only platform 1 (macOS): Swift's libraries also carry a Mac Catalyst version.
"""
from pathlib import Path
import re
import subprocess
import sys
from list_macho import machos

maximum = (0, 0, 0)
for path in machos(Path(sys.argv[1])):
    output = subprocess.run(["otool", "-l", str(path)], text=True,
                            capture_output=True, check=True).stdout
    values = re.findall(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?:1|MACOS)\s+minos (\d+)\.(\d+)(?:\.(\d+))?", output)
    if not values:
        raise SystemExit(f"no LC_BUILD_VERSION minos: {path}")
    maximum = max(maximum, *(tuple(int(n or 0) for n in value) for value in values))
print(f"{maximum[0]}.{maximum[1]}" + (f".{maximum[2]}" if maximum[2] else ""))
