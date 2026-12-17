#!/usr/bin/env bash
# Compila l'app e crea "MacBook CachyOS.app" nella radice della repo.
# Serve Xcode (o i Command Line Tools) con Swift 5.9+. L'app non contiene gli script: usa quelli della repo.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
APP="$REPO/MacBook CachyOS.app"
NAME=MacBookCachyOS

cd "$HERE"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/$NAME"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MacBook CachyOS</string>
    <key>CFBundleDisplayName</key><string>MacBook CachyOS</string>
    <key>CFBundleIdentifier</key><string>io.github.driftdev.macbook14-3-cachyos</string>
    <key>CFBundleExecutable</key><string>MacBookCachyOS</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Per aprire il Terminale con il comando che cancella o ridimensiona i dischi: password e conferma le scrivi tu.</string>
</dict>
</plist>
PLIST

# Firma ad-hoc (nessun account sviluppatore): su un altro Mac, al primo avvio tasto destro > Apri.
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "[!] codesign non riuscito: l'app parte comunque su questo Mac"

echo "Creata: $APP"
