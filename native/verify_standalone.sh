#!/bin/bash
# Inspect a standalone app without starting its GUI.
#   verify_standalone.sh <VoiceInput.app> [test.wav]
#     Optional WAV: transcribe it with the app's own executable (VoiceInput
#     --vi-transcribe drives the transcription worker, no UI); its text must
#     not be empty.
#   verify_standalone.sh --release <VoiceInput.app>
#     For a build to publish: makes known-speech WAVs with macOS
#     text-to-speech (say + afconvert), starts and stops a worker before any
#     request, switches models while the first is still loading, then
#     transcribes and requires the expected words; the signature check is
#     never skipped. A lite build uses the models in the checkout's models/
#     (or VOICEINPUT_MODEL_DIR for the default model).
# Both compile mlx.metallib again from the mlx-swift sources and require the
# packed one to be identical (tools/build_metallib.sh --check), so they need
# native/.build/checkouts and the Metal Toolchain the app was built with.
set -euo pipefail
RELEASE=0
if test "${1:-}" = --release; then RELEASE=1; shift; fi
if test "$#" -lt 1 || test "$#" -gt 2 || { test "$RELEASE" = 1 && test "$#" -ne 1; }; then
    echo "usage: $0 <VoiceInput.app> [test.wav] | $0 --release <VoiceInput.app>" >&2
    exit 2
fi
APP="$(cd "$1" && pwd)"
WAV="${2:-}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Outside the clean environment below: xcrun may need DEVELOPER_DIR.
METALLIB_PROBLEM=""
if ! METALLIB_CHECK="$(bash "$REPO_DIR/native/tools/build_metallib.sh" --check "$APP/Contents/Resources/mlx.metallib" 2>&1)"; then
    METALLIB_PROBLEM="mlx.metallib check failed: $METALLIB_CHECK"
else
    echo "mlx.metallib: identical to a fresh build of the mlx-swift sources"
fi
env -i HOME="$HOME" PATH=/usr/bin:/bin PYTHONDONTWRITEBYTECODE=1 VOICEINPUT_MODEL_DIR="${VOICEINPUT_MODEL_DIR:-}" \
    "${PYTHON:-/usr/bin/python3}" -I -B - "$APP" "$WAV" "$REPO_DIR" "${USER:-$(id -un)}" "$RELEASE" "$METALLIB_PROBLEM" <<'PY'
import json
import hashlib
import os
import plistlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]).resolve()
wav = sys.argv[2]
repo = Path(sys.argv[3])
# The builder's login name must not appear anywhere in the bundle.
user_marker = sys.argv[4].encode() if len(sys.argv[4]) >= 4 else None
release = sys.argv[5] == '1'
metallib_problem = sys.argv[6]
resources = app / 'Contents/Resources'
executable = app / 'Contents/MacOS/VoiceInput'
problems = []
info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
model = info.get('VIModelName')
minimum = tuple(map(int, info['LSMinimumSystemVersion'].split('.')))
bundled = resources / 'models' / str(model)
variant = 'full' if bundled.is_dir() else 'lite'
print(f'variant: {variant}, model: {model}, minimum macOS: {info["LSMinimumSystemVersion"]}')
# The plist's minimum is derived from the Mach-O files, so check it too.
if minimum > (14, 0):
    problems.append(f'LSMinimumSystemVersion {info["LSMinimumSystemVersion"]} is newer than macOS 14.0')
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
            digest_state = hashlib.sha256()
            with path.open('rb') as stream:
                while block := stream.read(1024 * 1024):
                    digest_state.update(block)
            digest = digest_state.hexdigest()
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
third_party = resources / 'Licenses/ThirdParty'
for required in ('mlx-swift', 'mlx-audio-swift', 'swift-transformers', 'mlx-swift-vendored-mlx'):
    if not any((third_party / required).glob('LICENSE*')):
        problems.append(f'missing third-party license: {third_party / required}')
if not (third_party / 'mlx.metallib-LICENSE.txt').is_file():
    problems.append('missing mlx.metallib-LICENSE.txt')
if metallib_problem:
    problems.append(metallib_problem)
metallib = resources / 'mlx.metallib'
if metallib.is_file():
    # Header: 'MTLB', ..., byte 11 platform (low 7 bits, 1 = macOS), then the
    # deployment target: major (2 bytes), minor.
    header = metallib.read_bytes()[:16]
    if len(header) < 16 or header[:4] != b'MTLB' or header[11] & 0x7f != 1:
        problems.append(f'not a macOS metallib: {metallib}')
    else:
        target = (int.from_bytes(header[12:14], 'little'), header[14])
        print(f'mlx.metallib deployment target: macOS {target[0]}.{target[1]}')
        if target > min(minimum, (14, 0)):
            problems.append(f'mlx.metallib needs macOS {target[0]}.{target[1]}, newer than 14.0 or the plist minimum')
for leftover in ('python', 'app'):
    if (resources / leftover).exists():
        problems.append(f'Python-era directory still bundled: {resources / leftover}')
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
                            or relative == 'Contents/Resources/mlx.metallib'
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

def load_commands(binary):
    """[(command, name or path)] of the dylib and rpath load commands."""
    text = subprocess.run(['otool', '-l', str(binary)], text=True, capture_output=True).stdout
    return re.findall(r'cmd (LC_\w*DYLIB|LC_RPATH)\n\s+cmdsize \d+\n\s+(?:name|path) (.*) \(offset \d+\)', text)


def in_bundle(path, binary):
    """`path` with @loader_path or @executable_path filled in, if that is a
    file inside the app; an absolute path is never one."""
    for prefix, base in (('@loader_path', binary.parent), ('@executable_path', executable.parent)):
        if path.startswith(prefix + '/') or path == prefix:
            found = Path(f'{base}{path[len(prefix):]}')
            return found.is_file() and inside(found)
    return False


# Every @ dependency that is not weak must be in the bundle. This Mac's
# /usr/lib/swift may have a library that an older macOS does not.
executable_rpaths = [path for command, path in load_commands(executable) if command == 'LC_RPATH']
for binary in machos:
    commands = load_commands(binary)
    rpaths = [path for command, path in commands if command == 'LC_RPATH'] + executable_rpaths
    for command, name in commands:
        if not name.startswith('@') or command in ('LC_RPATH', 'LC_ID_DYLIB', 'LC_LOAD_WEAK_DYLIB'):
            continue
        if name.startswith('@rpath/'):
            candidates = [rpath.rstrip('/') + name[len('@rpath'):] for rpath in rpaths]
        else:
            candidates = [name]
        if any(in_bundle(candidate, binary) for candidate in candidates):
            print(f'bundled dependency: {binary.name}: {name}')
        else:
            problems.append(f'dependency not in the bundle: {binary}: {name}')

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
        versions = re.findall(r'cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?:1|MACOS)\s+minos (\d+)\.(\d+)(?:\.(\d+))?', load.stdout)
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

def model_path(name):
    if variant == 'full' and name == model:
        return bundled
    override = os.environ.get('VOICEINPUT_MODEL_DIR')
    if override and name == model:
        return Path(override)
    return repo / 'models' / name


def selftest(options, language, wavs):
    """Run VoiceInput --vi-transcribe; returns its JSON lines or None."""
    try:
        result = subprocess.run([str(executable), '--vi-transcribe', *options, str(model_path(model)),
                                 language, *[str(Path(w).resolve()) for w in wavs]],
                                text=True, capture_output=True, timeout=600,
                                env={'HOME': str(Path.home()), 'PATH': '/usr/bin:/bin'})
        lines = [json.loads(line) for line in result.stdout.splitlines()]
    except (subprocess.TimeoutExpired, ValueError) as exc:
        problems.append(f'transcription failed: {exc}')
        return None
    segments = [line for line in lines if 'wav' in line]
    push = [line for line in lines if line.get('pushToTalk')]
    if result.returncode or len(segments) != len(wavs) or not push \
            or any(not isinstance(line.get('text'), str) or not line['text'].strip() for line in segments) \
            or push[0].get('text') != segments[0]['text'] or push[0].get('wavDeleted') is not True:
        problems.append(f'transcription failed: exit={result.returncode} '
                        f'output={result.stdout!r} stderr={result.stderr[-2000:]!r}')
        return None
    return lines


if variant == 'lite' and (wav or release):
    print(f'Real transcription uses EXTERNAL model: {model_path(model)}')
if release:
    # Known speech, made here, with the words that must come back.
    speech = [('en', 'Samantha', 'The quick brown fox jumps over the lazy dog.', ['fox', 'lazy dog']),
              ('zh', 'Tingting', '今天下午三点我们在会议室讨论新产品的发布计划。', ['会议室', '新产品'])]
    other = next(name for name in selectable if name != model)
    switch_from = model_path(other) if model_path(other).is_dir() else model_path(model)
    if switch_from == model_path(model):
        print(f'note: {other} not found; the model switch reloads {model}')
    work = Path(tempfile.mkdtemp(prefix='voiceinput-verify-'))
    try:
        for index, (language, voice, text, words) in enumerate(speech):
            aiff, wav_path = work / f'{language}.aiff', work / f'{language}.wav'
            subprocess.run(['say', '-v', voice, '-o', str(aiff), text], check=True)
            subprocess.run(['afconvert', '-f', 'WAVE', '-d', 'LEI16@16000', '-c', '1', str(aiff), str(wav_path)],
                           check=True)
            # First run: a worker stopped before any request, then a model
            # switch while the first worker still loads, before the first
            # recognition.
            options = ['--stop-first', '--switch-from', str(switch_from)] if index == 0 else []
            lines = selftest(options, language, [wav_path])
            if lines is None:
                continue
            if index == 0 and not (lines[0].get('stopFirst', {}).get('workerGone')
                                   and lines[1].get('switch', {}).get('launchedAfterOldExit')):
                problems.append(f'worker lifecycle check failed: {lines[:2]!r}')
            heard = next(line['text'] for line in lines if 'wav' in line)
            missing = [word for word in words if word.lower() not in heard.lower()]
            if missing:
                problems.append(f'{language} transcription {heard!r} lacks {missing}')
            else:
                print(f'Real transcription ({language}): {heard}')
    except (OSError, subprocess.CalledProcessError) as exc:
        problems.append(f'cannot make the speech WAVs: {exc}')
    finally:
        subprocess.run(['/usr/bin/trash', str(work)], capture_output=True)
elif wav:
    lines = selftest([], 'en', [wav])
    if lines is not None:
        print('Real transcription:', next(line['text'] for line in lines if 'wav' in line))
else:
    print('Real transcription: SKIPPED (no WAV supplied)')

if (app / 'Contents/UNSIGNED_TEST_BUILD.txt').exists() and release:
    problems.append('unsigned sandbox test bundle: not a release build')
elif (app / 'Contents/UNSIGNED_TEST_BUILD.txt').exists():
    print('codesign --verify --deep --strict: SKIPPED (unsigned sandbox test bundle)')
else:
    result = subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)],
                            text=True, capture_output=True)
    print('codesign --verify --deep --strict:', 'PASS' if result.returncode == 0 else 'FAIL')
    if result.returncode:
        problems.append(result.stderr.strip() or 'codesign verification failed')

for label, path in [('total', app), ('executable', executable),
                    ('metallib', resources / 'mlx.metallib'), ('models', resources / 'models')]:
    result = subprocess.run(['du', '-sh', str(path)], text=True, capture_output=True)
    print(f'{label}: {result.stdout.strip()}')

for problem in problems:
    print('ERROR:', problem, file=sys.stderr)
if problems:
    raise SystemExit(1)
print('Standalone verification passed')
PY
