#!/bin/zsh
# Builds the app and puts it in dist/Bellboard-<version>.dmg. Leaves dist/Bellboard.app alone, so it can stay open.
set -euo pipefail
cd "${0:A:h}/.."
version=$(sed -n 's/^version = "\(.*\)"/\1/p' engine/Cargo.toml | head -1)
dmg=$PWD/dist/Bellboard-$version.dmg
work=$(mktemp -d)
trap 'hdiutil detach -quiet "$work/look" 2>/dev/null || true; rm -rf "$work"' EXIT
tools/build.sh "$work"
swiftc -swift-version 6 -module-cache-path "$work/cache" -o "$work/background" tools/dmg/main.swift app/Sources/Buddies/*.swift
"$work/background" "$work/background.png" 1
"$work/background" "$work/background@2x.png" 2
mkdir -p dist
uv run -q --no-project --with dmgbuild==2.0.0 dmgbuild -s tools/dmg/settings.py \
  -D app="$work/Bellboard.app" -D background="$work/background.png" Bellboard "$work/new.dmg"
# What is inside has to be the app that was built, still signed.
hdiutil verify -quiet "$work/new.dmg"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/look" "$work/new.dmg"
codesign --verify --strict "$work/look/Bellboard.app"
diff -r "$work/Bellboard.app" "$work/look/Bellboard.app"
[[ $(readlink "$work/look/Applications") == /Applications ]]
hdiutil detach -quiet "$work/look"
mv -f "$work/new.dmg" "$dmg"
echo "$dmg"
