#!/bin/bash
# Rebuild the local macOS bundle with Python + PyInstaller, Xcode tools and librsvg.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
target="${1:-Lab Monitor.app}/Contents"
mkdir -p "$target/MacOS" "$target/Resources/static" "$tmp/Logo.iconset"
if [[ "$target" != "Lab Monitor.app/Contents" ]]; then
  cp "Lab Monitor.app/Contents/Info.plist" "$target/"
fi
export PYINSTALLER_CONFIG_DIR="$tmp/cache"
if "${PYTHON:-python3}" -c "import PyInstaller" 2>/dev/null; then
  "${PYTHON:-python3}" -m PyInstaller --onefile --log-level WARN --name monitor-service \
    --workpath "$tmp/work" --specpath "$tmp" --distpath "$tmp" server.py
elif [[ -x "$target/MacOS/monitor-service" ]]; then
  echo "PyInstaller not found; reusing existing monitor-service binary."
  cp "$target/MacOS/monitor-service" "$tmp/monitor-service"
else
  echo "Error: PyInstaller is required to build monitor-service." >&2
  exit 1
fi
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" native/*.swift -o "$tmp/launch"
cat > "$tmp/logo.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<rect x="100" y="100" width="824" height="824" rx="186" fill="#fbfbfa" stroke="#dededb" stroke-width="4"/>
<g transform="translate(176 176) scale(21)">
SVG
sed -n '/<path /p' static/icon.svg >> "$tmp/logo.svg"
echo '</g></svg>' >> "$tmp/logo.svg"
for size in 16 32 128 256 512; do
  name="$tmp/Logo.iconset/icon_${size}x${size}"
  rsvg-convert -w "$size" -h "$size" "$tmp/logo.svg" > "$name.png"
  rsvg-convert -w "$((size*2))" -h "$((size*2))" "$tmp/logo.svg" > "$name@2x.png"
done
iconutil -c icns "$tmp/Logo.iconset" -o "$target/Resources/LabMonitor.icns"
cp index.html "$target/Resources/"
cp static/{app.js,i18n.js,style.css,tokens.css,icon.svg} "$target/Resources/static/"
for bin in launch monitor-service; do
  mv -f "$tmp/$bin" "$target/MacOS/$bin"
  codesign -fs - "$target/MacOS/$bin"
done
codesign -fs - "$target/.."
codesign --verify --deep --strict "$target/.."
