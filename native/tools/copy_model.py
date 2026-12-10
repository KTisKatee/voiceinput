#!/usr/bin/env python3
"""Copy only files named in the signed bundle's model manifest."""
from pathlib import Path
import json
import shutil
import sys

source, target, manifest_path = map(Path, sys.argv[1:])
target.mkdir(parents=True)
manifest = json.loads(manifest_path.read_text())
for item in manifest["files"]:
    name = item["name"]
    if Path(name).name != name or name.lower().endswith(".md"):
        raise SystemExit(f"invalid manifest file: {name}")
    source_file = source / name
    if source_file.stat().st_size != item["size"]:
        raise SystemExit(f"model size mismatch: {source_file}")
    shutil.copy2(source_file, target / name)
