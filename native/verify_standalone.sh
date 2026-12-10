#!/bin/bash
# Inspect a standalone app without starting its GUI. Optional second argument
# is a WAV to send through the resident daemon protocol for real inference.
set -euo pipefail
if test "$#" -lt 1 || test "$#" -gt 2; then
    echo "usage: $0 <VoiceInput.app> [test.wav]" >&2
    exit 2
fi
APP="$(cd "$1" && pwd)"
WAV="${2:-}"
PYTHON="$APP/Contents/Resources/python/bin/python3.12"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
test -x "$PYTHON"
env -i HOME="$HOME" PATH=/usr/bin:/bin PYTHONDONTWRITEBYTECODE=1 HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 \
    "$PYTHON" -I -B - "$APP" "$WAV" "$REPO_DIR" "${USER:-$(id -un)}" <<'PY'
import json
import hashlib
import os
import plistlib
from pathlib import Path
import re
import subprocess
import sys

app = Path(sys.argv[1]).resolve()
wav = sys.argv[2]
repo = Path(sys.argv[3])
# The builder's login name must not appear anywhere in the bundle.
user_marker = sys.argv[4].encode() if len(sys.argv[4]) >= 4 else None
resources = app / 'Contents/Resources'
python = resources / 'python/bin/python3.12'
problems = []
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
model = info.get('VIModelName')
minimum = tuple(map(int, info['LSMinimumSystemVersion'].split('.')))
bundled = resources / 'models' / str(model)
variant = 'full' if bundled.is_dir() else 'lite'
print(f'variant: {variant}, model: {model}, minimum macOS: {info["LSMinimumSystemVersion"]}')
selectable = ['Qwen3-ASR-0.6B-MLX-8bit', 'Qwen3-ASR-1.7B-MLX-8bit']
if model not in selectable:
    problems.append(f'VIModelName is not a selectable model: {model}')
try:
    for name in selectable:
        manifest = json.loads((resources / 'model-manifests' / f'{name}.json').read_text())
        files = [item for item in json.loads((repo / 'vendor' / f'{name}.files.json').read_text())
                 if not item['name'].lower().endswith('.md')]
        if manifest.get('model') != name or manifest.get('files') != files or len(manifest.get('sources', [])) != 3:
            problems.append(f'model manifest for {name} differs from vendor file list or sources')
    extra = sorted(p.name for p in (resources / 'model-manifests').iterdir()
                   if p.name not in {f'{name}.json' for name in selectable})
    if extra:
        problems.append(f'unexpected model manifests: {extra}')
    expected = [item for item in json.loads((repo / 'vendor' / f'{model}.files.json').read_text())
                if not item['name'].lower().endswith('.md')]
    if variant == 'full':
        for item in expected:
            path = bundled / item['name']
            if not path.is_file() or path.stat().st_size != item['size']:
                problems.append(f'missing or wrong size bundled model file: {path}')
                continue
            with path.open('rb') as stream:
                digest = hashlib.file_digest(stream, 'sha256').hexdigest()
            if digest.lower() != item['sha256'].lower():
                problems.append(f'wrong bundled model hash: {path}')
except (OSError, ValueError, TypeError) as exc:
    problems.append(f'model manifest missing or invalid: {exc}')
if variant == 'lite' and (resources / 'models').exists():
    problems.append('lite bundle contains a models directory')
for license_name in ('VoiceInput-LICENSE.txt', 'Qwen3-ASR-LICENSE.txt', 'NOTICE.txt'):
    license_path = resources / 'Licenses' / license_name
    if not license_path.is_file() or license_path.stat().st_size == 0:
        problems.append(f'missing/empty license: {license_path}')
license_text = (resources / 'Licenses/Qwen3-ASR-LICENSE.txt').read_bytes() \
    if (resources / 'Licenses/Qwen3-ASR-LICENSE.txt').is_file() else b''
if license_text != (repo / 'native/licenses/Qwen3-ASR-LICENSE.txt').read_bytes() \
        or not license_text.lstrip().startswith(b'Apache License'):
    problems.append('Qwen3-ASR-LICENSE.txt is not the vendored Apache License 2.0 text')
for sound in ('start', 'stop', 'lock'):
    sound_path = resources / f'{sound}.m4a'
    if not sound_path.is_file() or sound_path.stat().st_size == 0:
        problems.append(f'missing/empty cue sound: {sound_path}')
    elif sound_path.read_bytes() != (repo / 'native/sounds' / f'{sound}.m4a').read_bytes():
        problems.append(f'cue sound differs from native/sounds: {sound_path}')
own_license = resources / 'Licenses/VoiceInput-LICENSE.txt'
own_text = own_license.read_bytes() if own_license.is_file() else b''
if own_text != (repo / 'LICENSE').read_bytes() or not own_text.lstrip().startswith(b'MIT License'):
    problems.append('VoiceInput-LICENSE.txt is not the repository MIT LICENSE')

def inside(path):
    try:
        Path(path).resolve().relative_to(app)
        return True
    except ValueError:
        return False

print('sys.prefix:', sys.prefix)
print('sys.path:', json.dumps(sys.path, indent=2))
if not inside(sys.prefix):
    problems.append(f'sys.prefix outside app: {sys.prefix}')
for path in sys.path:
    if not path or not inside(path):
        problems.append(f'sys.path outside app: {path!r}')

magic = {b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca',
         b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'}
machos = []
third_party_user_paths = set()
for base, dirs, names in os.walk(app, followlinks=False):
    for name in dirs + names:
        path = Path(base) / name
        if path.is_symlink() and not inside(path):
            problems.append(f'external symlink: {path} -> {os.readlink(path)}')
        elif path.is_symlink() and not path.exists():
            problems.append(f'broken symlink: {path} -> {os.readlink(path)}')
    for name in names:
        path = Path(base) / name
        if path.is_symlink():
            continue
        with path.open('rb') as stream:
            header = stream.read(4)
            if header in magic:
                machos.append(path)
            stream.seek(0)
            overlap = b''
            offset = 0
            while chunk := stream.read(1024 * 1024):
                data = overlap + chunk
                relative = path.relative_to(app).as_posix()
                own_file = (relative == 'Contents/MacOS/VoiceInput'
                            or relative == 'Contents/Info.plist'
                            or relative.startswith('Contents/Resources/app/')
                            or relative.startswith('Contents/Resources/model-manifests/')
                            or relative.startswith('Contents/Resources/Licenses/')
                            or relative.endswith('.lproj/InfoPlist.strings'))
                for needle in [b'/Users/'] + ([user_marker] if user_marker else []):
                    start = max(0, len(overlap) - len(needle) + 1)
                    while (found := data.find(needle, start)) >= 0:
                        absolute = offset - len(overlap) + found
                        if needle == user_marker or own_file:
                            problems.append(f'embedded {needle.decode()}: {path}: byte {absolute}')
                        else:
                            third_party_user_paths.add(relative)
                        start = found + len(needle)
                overlap = data[-16:]
                offset += len(chunk)

for relative in sorted(third_party_user_paths):
    print(f'third-party /Users/ path (informational): {relative}')

for binary in machos:
    result = subprocess.run(['otool', '-L', str(binary)], text=True, capture_output=True)
    if result.returncode:
        problems.append(f'otool failed: {binary}: {result.stderr.strip()}')
        continue
    for line in result.stdout.splitlines()[1:]:
        dependency = line.strip().split(' (', 1)[0]
        if dependency.startswith('/') and not (
            dependency.startswith('/usr/lib/') or dependency.startswith('/System/')
            or inside(dependency)):
            problems.append(f'external Mach-O dependency: {binary}: {dependency}')
    load = subprocess.run(['otool', '-l', str(binary)], text=True, capture_output=True)
    if load.returncode:
        problems.append(f'otool load commands failed: {binary}: {load.stderr.strip()}')
    else:
        lines = load.stdout.splitlines()
        versions = re.findall(r'cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform \S+\s+minos (\d+)\.(\d+)(?:\.(\d+))?', load.stdout)
        if not versions:
            problems.append(f'no LC_BUILD_VERSION minos: {binary}')
        for version in versions:
            value = tuple(int(part or 0) for part in version)
            if value > minimum + (0,) * (3 - len(minimum)):
                problems.append(f'Mach-O minos {".".join(str(n) for n in value)} exceeds plist: {binary}')
        for index, line in enumerate(lines):
            if 'cmd LC_RPATH' in line and index + 2 < len(lines):
                rpath = lines[index + 2].strip().removeprefix('path ').split(' (offset ', 1)[0]
                if rpath.startswith('/') and not rpath.startswith(('/usr/lib/', '/System/')):
                    problems.append(f'external Mach-O rpath: {binary}: {rpath}')
print(f'Mach-O files inspected: {len(machos)}')

# Verify the import path even without a WAV. scipy is only needed by the
# optional mlx_audio resampler; Qwen3-ASR receives 16 kHz numpy input here.
import_code = ("import sys; sys.path.insert(0,sys.argv[1]); "
               "import voiceinput.daemon; assert 'scipy' not in sys.modules, "
               "'scipy loaded by daemon import'")
import_result = subprocess.run([str(python), '-I', '-B', '-c', import_code,
                                str(resources / 'app')], env={
    'HOME': str(Path.home()), 'PATH': '/usr/bin:/bin',
    'PYTHONDONTWRITEBYTECODE': '1', 'HF_HUB_OFFLINE': '1',
    'TRANSFORMERS_OFFLINE': '1'}, text=True, capture_output=True)
if import_result.returncode:
    problems.append(f'daemon import or scipy check failed: {import_result.stderr[-2000:]}')

if wav:
    request = json.dumps({'wav': str(Path(wav).resolve()), 'language': 'en'}) + '\n'
    code = ("import sys; sys.path.insert(0,sys.argv[1]); "
            "import voiceinput.daemon as daemon; "
            "assert 'scipy' not in sys.modules, 'scipy loaded before inference'; "
            "daemon.main(); "
            "assert 'scipy' not in sys.modules, 'scipy loaded during inference'")
    env = {'HOME': str(Path.home()), 'PATH': '/usr/bin:/bin',
           'PYTHONDONTWRITEBYTECODE': '1',
           'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1',
           'VOICEINPUT_MODEL_DIR': str(bundled if variant == 'full' else repo / 'models' / model)}
    if variant == 'lite':
        print(f'Real daemon transcription uses EXTERNAL model: {env["VOICEINPUT_MODEL_DIR"]}')
    try:
        result = subprocess.run([str(python), '-I', '-B', '-c', code, str(resources / 'app')],
                                input=request, text=True, capture_output=True,
                                env=env, timeout=300, cwd=resources)
        lines = [json.loads(line) for line in result.stdout.splitlines()]
        if result.returncode or len(lines) != 2 or lines[0] != {'ready': True} \
                or not isinstance(lines[1].get('text'), str):
            problems.append(f'daemon transcription failed: exit={result.returncode} '
                            f'output={result.stdout!r} stderr={result.stderr[-2000:]!r}')
        else:
            print('Real daemon transcription:', lines[1]['text'])
    except (subprocess.TimeoutExpired, ValueError) as exc:
        problems.append(f'daemon transcription failed: {exc}')
else:
    print('Real daemon transcription: SKIPPED (no WAV supplied)')

if (app / 'Contents/UNSIGNED_TEST_BUILD.txt').exists():
    print('codesign --verify --deep --strict: SKIPPED (unsigned sandbox test bundle)')
else:
    result = subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)],
                            text=True, capture_output=True)
    print('codesign --verify --deep --strict:', 'PASS' if result.returncode == 0 else 'FAIL')
    if result.returncode:
        problems.append(result.stderr.strip() or 'codesign verification failed')

for label, path in [('total', app), ('python', resources / 'python'),
                    ('app', resources / 'app'), ('models', resources / 'models')]:
    result = subprocess.run(['du', '-sh', str(path)], text=True, capture_output=True)
    print(f'{label}: {result.stdout.strip()}')

for problem in problems:
    print('ERROR:', problem, file=sys.stderr)
if problems:
    raise SystemExit(1)
print('Standalone verification passed')
PY
