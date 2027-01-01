#!/bin/bash
# Build a clean native macOS bundle without SDK or service files from a previous app.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
app="${1:-Lab Monitor.app}"
[[ "$app" = *.app && ! -L "$app" ]] || exit 1
mkdir -p "$(dirname "$app")"
target="$tmp/Lab Monitor.app/Contents"
mkdir -p "$tmp/Logo.iconset"
deployment="$(uname -m)-apple-macosx$(plutil -extract LSMinimumSystemVersion raw native/Info.plist)"
"${PYTHON:-python3}" -B -m unittest discover -s tests
mkdir "$tmp/tests"
swiftc -target "$deployment" -parse-as-library -module-cache-path "$tmp/modules" native/Models.swift native/MonitorStore.swift native/Components.swift \
    tests/test_native.swift -o "$tmp/tests/test-native"
"$tmp/tests/test-native"
swiftc -O -target "$deployment" -parse-as-library -module-cache-path "$tmp/modules" native/*.swift -o "$tmp/launch"
cat > "$tmp/logo.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<rect x="100" y="100" width="824" height="824" rx="186" fill="#fbfbfa" stroke="#dededb" stroke-width="4"/>
<g transform="translate(176 176) scale(21)">
SVG
sed -n '/<path /p' native/icon.svg >> "$tmp/logo.svg"
echo '</g></svg>' >> "$tmp/logo.svg"
for size in 16 32 128 256 512; do
  name="$tmp/Logo.iconset/icon_${size}x${size}"
  rsvg-convert -w "$size" -h "$size" "$tmp/logo.svg" > "$name.png"
  rsvg-convert -w "$((size*2))" -h "$((size*2))" "$tmp/logo.svg" > "$name@2x.png"
done
iconutil -c icns "$tmp/Logo.iconset" -o "$tmp/LabMonitor.icns"
# Share the signed runtime inside the app. Single-file helpers unpack the
# interpreter on every launch, including every local archive operation.
cat > "$tmp/worker.spec" <<'PY'
import os
a = Analysis([os.environ["MONITOR_SOURCE"]])
worker = EXE(PYZ(a.pure), a.scripts, [], exclude_binaries=True, name="monitor-service", console=True)
app = BUNDLE(worker, a.binaries, a.datas, name="Lab Monitor.app",
             icon=os.path.join(SPECPATH, "LabMonitor.icns"), bundle_identifier="top.lfgn.lab-monitor")
PY
PYINSTALLER_CONFIG_DIR="$tmp/cache" MONITOR_SOURCE="$PWD/server.py" \
    "${PYTHON:-python3}" -m PyInstaller --log-level WARN --workpath "$tmp/work" --distpath "$tmp" "$tmp/worker.spec"
cp native/Info.plist "$target/"
mv "$tmp/launch" "$target/MacOS/launch"
for bin in launch monitor-service; do
  codesign -fs - "$target/MacOS/$bin"
done
codesign -fs - "$target/.."
codesign --verify --deep --strict "$target/.."
if [[ -e "$app" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "top.lfgn.lab-monitor" ]] || exit 1
  mv "$app" "$tmp/prior.app"
fi
mv "$tmp/Lab Monitor.app" "$app" || { mv "$tmp/prior.app" "$app"; exit 1; }
