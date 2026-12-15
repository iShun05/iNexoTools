#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
target="${CARGO_TARGET_DIR:-$PWD/target}"
if [[ $# != 1 || -e "$1" || "$1" != *.app ]]; then
  echo 'Uso: scripts/bundle-macos.sh /ruta/nueva/iNexoScreenshot.app' >&2
  exit 2
fi
app="$1"
cargo build --locked --release
mkdir -p "$app/Contents"/{MacOS,Resources}
install -m 755 "$target/release/inexoscreenshot" "$app/Contents/MacOS/inexoscreenshot"
xcrun swiftc -O scripts/ocr-macos.swift -o "$app/Contents/MacOS/inexo-vision"
/usr/bin/codesign --force --sign - "$app/Contents/MacOS/inexo-vision"
cp icons/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>iNexoScreenshot</string>
<key>CFBundleDisplayName</key><string>iNexoScreenshot</string>
<key>CFBundleIdentifier</key><string>dev.inexo.screenshot</string>
<key>CFBundleVersion</key><string>2</string>
<key>CFBundleShortVersionString</key><string>0.2.0</string>
<key>CFBundleExecutable</key><string>inexoscreenshot</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSScreenCaptureUsageDescription</key><string>iNexoScreenshot necesita acceso a la pantalla para crear la captura que solicites.</string>
</dict></plist>
PLIST
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict --verbose=2 "$app"
