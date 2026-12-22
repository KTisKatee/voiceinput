#!/usr/bin/env python3
"""Check for (or overwrite) build paths the compilers' prefix maps miss.

The build passes -file-prefix-map (Swift) and -ffile-prefix-map (C/C++) so
source paths compiled in (__FILE__ in MLX's error messages, #file in Swift)
read "./..." instead of the build machine's path. SwiftPM's swiftbuild build
system leaves nothing else, so make_standalone.sh runs this with --expect 0,
as a check. The native build system leaves one, a string literal in its
generated resource-bundle accessor for swift-transformers'
Hub module: the absolute path of its bundle in the build directory, a
fallback place to look for it. VoiceInput never uses that bundle (the
Qwen3-ASR tokenizer config names its class), so the path is replaced in place
by a same-length path that does not exist.

Only the __TEXT,__cstring section is searched and patched, and the number of
build paths found there must be exactly --expect (default 1); a path anywhere
else in the file, or a different count, is an error: the prefix maps are not
doing their job, or the dependencies changed. Each hit must also be exactly
the expected string, a whole C string: <build dir>/--target (default
arm64-apple-macosx/release/swift-transformers_Hub.bundle) from its first byte
to its terminating NUL; anything else is an error and nothing is written.
Usage:
redact_build_paths.py [--expect N] [--target RELATIVE] <executable> <build dir>
"""
from pathlib import Path
import subprocess
import sys

args = sys.argv[1:]
expect = 1
target = "arm64-apple-macosx/release/swift-transformers_Hub.bundle"
while args[:1] in (["--expect"], ["--target"]):
    if args[0] == "--expect":
        expect = int(args[1])
    else:
        target = args[1]
    args = args[2:]
if len(args) != 2:
    sys.exit("usage: redact_build_paths.py [--expect N] [--target RELATIVE] <executable> <build dir>")
binary, build_dir = Path(args[0]), args[1].rstrip("/")
needle = (build_dir + "/").encode()
expected = (build_dir + "/" + target).encode()
replacement = b"/" + b"_" * (len(needle) - 2) + b"/"
data = bytearray(binary.read_bytes())

# The file offset and size of __TEXT,__cstring (thin arm64 executable).
load = subprocess.run(["otool", "-l", str(binary)], check=True, capture_output=True, text=True).stdout
section = None
lines = [line.strip() for line in load.splitlines()]
for index, line in enumerate(lines):
    if line == "sectname __cstring" and lines[index + 1] == "segname __TEXT":
        fields = dict(item.split(None, 1) for item in lines[index + 2:index + 8] if " " in item)
        section = (int(fields["offset"]), int(fields["size"], 16))
        break
if section is None:
    sys.exit(f"{binary}: no __TEXT,__cstring section")
start, size = section

hits = []
position = data.find(needle)
while position >= 0:
    hits.append(position)
    position = data.find(needle, position + 1)
outside = [hit for hit in hits if not start <= hit < start + size]
if outside:
    sys.exit(f"{binary}: build path outside __TEXT,__cstring at {outside}")
if len(hits) != expect:
    found = [bytes(data[hit:data.index(0, hit)]).decode(errors="replace") for hit in hits]
    sys.exit(f"{binary}: expected {expect} build path(s) in __TEXT,__cstring, found {len(hits)}: {found}")
for hit in hits:
    end = data.find(0, hit)
    found = bytes(data[hit:end])
    whole = hit > 0 and data[hit - 1] == 0
    if not whole or found != expected:
        sys.exit(f"{binary}: build path at {hit} is not the expected string {expected.decode(errors='replace')!r}: "
                 f"{found.decode(errors='replace')!r}{'' if whole else ' (inside a longer string)'}")
for hit in hits:
    data[hit:hit + len(needle)] = replacement
binary.write_bytes(bytes(data))
print(f"redacted {len(hits)} build path(s) in {binary.name}")
