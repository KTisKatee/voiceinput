#!/usr/bin/env python3
"""Remove build-machine IDs and rpaths before code signing."""
from pathlib import Path
import subprocess
import sys
from list_macho import machos

for path in machos(Path(sys.argv[1])):
    if path.suffix == ".dylib":
        result = subprocess.run(["otool", "-D", str(path)], text=True,
                                capture_output=True, check=True)
        lines = result.stdout.splitlines()
        if len(lines) > 1 and lines[1].startswith("/") and not lines[1].startswith(("/usr/lib/", "/System/")):
            new_id = ("@rpath/" if path.name == "libpython3.12.dylib" else "@loader_path/") + path.name
            subprocess.run(["install_name_tool", "-id", new_id, str(path)], check=True)
    result = subprocess.run(["otool", "-l", str(path)], text=True,
                            capture_output=True, check=True)
    lines = result.stdout.splitlines()
    for index, line in enumerate(lines):
        if "cmd LC_RPATH" in line and index + 2 < len(lines):
            rpath = lines[index + 2].strip().removeprefix("path ").split(" (offset ", 1)[0]
            if rpath.startswith("/") and not rpath.startswith(("/usr/lib/", "/System/")):
                subprocess.run(["install_name_tool", "-delete_rpath", rpath, str(path)], check=True)
