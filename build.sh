#!/bin/bash
set -eu
cd "$(dirname "$0")"
bundle="SHistory.app/Contents"
mkdir -p "$bundle/MacOS"
cp Info.plist "$bundle/Info.plist"
mkdir -p "$bundle/Resources"
assets=$(mktemp -d)
trap 'rm -rf "$assets"' EXIT
icons="$assets/App.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
    sips -s format png -z "$size" "$size" Icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    double=$((2*size))
    sips -s format png -z "$double" "$double" Icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
python3 - "$icons" "$bundle/Resources/App.icns" <<'ICON'
import struct
import sys
from pathlib import Path
blocks = []
for tag, name in [("icp4","16x16"), ("ic11","16x16@2x"), ("icp5","32x32"),
                  ("ic12","32x32@2x"), ("ic07","128x128"), ("ic13","128x128@2x"),
                  ("ic08","256x256"), ("ic14","256x256@2x"), ("ic09","512x512"),
                  ("ic10","512x512@2x")]:
    data = (Path(sys.argv[1]) / ("icon_" + name + ".png")).read_bytes()
    assert data.startswith(bytes.fromhex("89504e470d0a1a0a"))
    blocks.append(struct.pack(">4sI", tag.encode(), len(data)+8) + data)
payload = b"".join(blocks)
Path(sys.argv[2]).write_bytes(struct.pack(">4sI", b"icns", len(payload)+8) + payload)
ICON
xcrun swiftc -O -target arm64-apple-macos14.0 -module-cache-path "${TMPDIR:-/tmp}/shistory-swift-cache" History.swift main.swift -o "$bundle/MacOS/SHistory"
codesign --force --sign - SHistory.app
