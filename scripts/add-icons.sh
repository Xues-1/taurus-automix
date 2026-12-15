#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 -B - "$ROOT/icons" "$@" <<'PY'
import plistlib
from pathlib import Path
import re
import shutil
import subprocess
import sys

if len(sys.argv) not in (3, 4):
    sys.exit("usage: add-icons.sh <app> [pre-rendered-icons] | --render <out>")
render = sys.argv[2] == "--render"
if render and len(sys.argv) != 4:
    sys.exit("--render needs an output directory")
app = Path(sys.argv[3] if render else sys.argv[2])
if render:
    app.mkdir(parents=True, exist_ok=True)
prebuilt = len(sys.argv) == 4 and not render
source = Path(sys.argv[3] if prebuilt else sys.argv[1])
sizes = {"@2x.png": 120, "@3x.png": 180, "@2x~ipad.png": 152}
names = sorted({png.stem.split("@")[0] if prebuilt else png.stem for png in source.glob("*.png")})
if not names:
    if render or prebuilt:
        sys.exit(f"no icons in {source}")
    sys.exit(0)
for name in names:
    if not re.fullmatch(r"[A-Za-z0-9_-]+", name):
        sys.exit(f"invalid alternate icon name: {name}")
    png = source / f"{name}.png"
    if prebuilt:
        for suffix in sizes:
            shutil.copyfile(source / (name + suffix), app / (name + suffix))
    elif shutil.which("sips"):
        for suffix, size in sizes.items():
            subprocess.run(["sips", "-s", "format", "png", "-z", str(size), str(size),
                            png, "--out", app / (name + suffix)], check=True, stdout=subprocess.DEVNULL)
    else:
        from PIL import Image
        with Image.open(png) as image:
            for suffix, size in sizes.items():
                image.resize((size, size), Image.Resampling.LANCZOS).save(app / (name + suffix))
if render:
    sys.exit(0)

plist_path = app / "Info.plist"
raw = plist_path.read_bytes()
fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist00") else plistlib.FMT_XML
data = plistlib.loads(raw)
for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
    icons = data.get(key)
    if not isinstance(icons, dict):
        continue
    alt = icons.get("CFBundleAlternateIcons")
    if not isinstance(alt, dict):
        alt = {}
        icons["CFBundleAlternateIcons"] = alt
    for name in names:
        alt[name] = {"CFBundleIconFiles": [name]}
with plist_path.open("wb") as f:
    plistlib.dump(data, f, fmt=fmt)
PY
