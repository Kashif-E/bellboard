#!/bin/zsh
# Builds dist/Bellboard.app, signed for this Mac only. With a folder after it, the app goes there instead.
set -euo pipefail
cd "${0:A:h}/.."
export PATH="$(brew --prefix rustup)/bin:$PATH"
out=${1:-dist}
app=$out/Bellboard.app
if pgrep -f "${app:A}/Contents/MacOS/" >/dev/null; then
  echo "Quit $app first: replacing it would end the sessions in it." >&2
  exit 1
fi
jobs=${JOBS:-4}
# Rust writes the full path of every library file into the app. Nobody needs to know whose folder it was.
(cd engine && RUSTFLAGS="--remap-path-prefix=$HOME=~" cargo build --release -j "$jobs")
(cd app && swift build -c release --jobs "$jobs" --product Bellboard)
built=$(cd app && swift build -c release --show-bin-path)
version=$(sed -n 's/^version = "\(.*\)"/\1/p' engine/Cargo.toml | head -1)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
new=$work/Bellboard.app
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources" "$work/icon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s assets/icon.png --out "$work/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) assets/icon.png --out "$work/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$work/icon.iconset" -o "$new/Contents/Resources/Bellboard.icns"
cp "$built/Bellboard" "$new/Contents/MacOS/Bellboard"
# The notes for a debugger name every folder it was built in.
strip -S "$new/Contents/MacOS/Bellboard"
for bundle in "$built"/*.bundle(N); do cp -R "$bundle" "$new/Contents/Resources/"; done
cat > "$new/Contents/Info.plist" <<P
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
<key>NSMicrophoneUsageDescription</key><string>Bellboard listens only while you are speaking to a session. The words are worked out on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Bellboard turns what you say into text for Claude Code, on this Mac.</string>
</dict></plist>
P
codesign --force --sign - "$new"
codesign --verify --strict "$new"
# Swapped in whole, so a failed build never leaves half an app.
mkdir -p "$out"
rm -rf "$app"
mv "$new" "$app"
echo "$app"
