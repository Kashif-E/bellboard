#!/bin/zsh
# Builds dist/Bellboard.app, signed for this Mac only.
set -euo pipefail
cd "${0:A:h}/.."
export PATH="$(brew --prefix rustup)/bin:$PATH"
cargo build --release
tools/ear.sh target/ear/bellboard-ear
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
app=dist/Bellboard.app
rm -rf "$app" dist/icon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist/icon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s assets/icon.png --out dist/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) assets/icon.png --out dist/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns dist/icon.iconset -o "$app/Contents/Resources/Bellboard.icns"
rm -rf dist/icon.iconset
cp target/release/bellboard "$app/Contents/MacOS/Bellboard"
cp target/ear/bellboard-ear "$app/Contents/MacOS/bellboard-ear"
cp assets/fonts/OFL.txt "$app/Contents/Resources/IBM-Plex-Mono-OFL.txt"
cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Bellboard</string>
<key>CFBundleDisplayName</key><string>Bellboard</string>
<key>CFBundleIdentifier</key><string>app.bellboard.Bellboard</string>
<key>CFBundleExecutable</key><string>Bellboard</string>
<key>CFBundleIconFile</key><string>Bellboard</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$version</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Bellboard brings the Terminal window of a running session to the front when you ask it to.</string>
<key>NSMicrophoneUsageDescription</key><string>Bellboard listens only while you are speaking to a session. The words are worked out on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Bellboard turns what you say into text for Claude Code, on this Mac.</string>
</dict></plist>
P
codesign --force --sign - "$app/Contents/MacOS/bellboard-ear"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "$app"
