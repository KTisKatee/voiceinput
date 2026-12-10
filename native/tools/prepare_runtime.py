#!/usr/bin/env python3
"""Copy relocatable Python and daemon packages, replacing installed MLX wheels."""
from pathlib import Path
import shutil
import sys
import zipfile

source, venv, resources, repo = map(Path, sys.argv[1:])
runtime = resources / "python"
excluded = {
    "pip", "pytest", "_pytest", "PyObjCTest", "PyObjCTools", "rumps",
    "pynput", "sounddevice", "_sounddevice.py", "_sounddevice_data",
    "pygments", "objc", "AppKit", "ApplicationServices", "Cocoa",
    "CoreFoundation", "CoreText", "Foundation", "HIServices", "PrintCore",
    "Quartz", "iniconfig", "pluggy", "py.py", "_virtualenv.pth",
    "_virtualenv.py", "mlx",
    "scipy",
}
excluded_prefixes = (
    "pip-", "pytest-", "pyobjc_", "rumps-", "pynput-", "sounddevice-",
    "pygments-", "iniconfig-", "pluggy-", "mlx-", "mlx_metal-",
    "scipy-",
)


def ignore(directory, names):
    path = Path(directory).resolve()
    return {name for name in names if name in {"__pycache__", "sboms"}
            or (name == "README.md" and directory.endswith("/mlx_audio/tts/models/bailingmm"))
            or name.endswith((".pyc", ".pyo", ".pth"))
            or (path == venv.resolve() and
                (name in excluded or name.lower().startswith(excluded_prefixes)))
            or (path == (source / "lib/python3.12/site-packages").resolve()
                and (name == "pip" or name.startswith("pip-")))}


shutil.copytree(source.resolve(), runtime, symlinks=False, ignore=ignore)
site = runtime / "lib/python3.12/site-packages"
shutil.copytree(venv, site, symlinks=False, dirs_exist_ok=True, ignore=ignore)
for wheel in sorted((repo / "vendor/wheels-macos14").glob("*.whl")):
    with zipfile.ZipFile(wheel) as archive:
        archive.extractall(site)
if len(list((repo / "vendor/wheels-macos14").glob("*.whl"))) != 2:
    raise SystemExit("expected exactly two macOS 14 MLX wheels")
app = resources / "app"
app.mkdir()
shutil.copytree(repo / "voiceinput", app / "voiceinput", symlinks=False, ignore=ignore)
sysconfig = runtime / "lib/python3.12/_sysconfigdata__darwin_darwin.py"
sysconfig.write_text(sysconfig.read_text().replace(str(source.resolve()), "@VOICEINPUT_RUNTIME@"))
ntpath = runtime / "lib/python3.12/ntpath.py"
ntpath.write_text(ntpath.read_text().replace("C:/Users/Barney", "C:/Accounts/Barney"))
