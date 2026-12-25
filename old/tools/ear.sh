#!/bin/zsh
# Builds the speech helper: ear.sh <output path>
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p "${1:h}"
swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macos26.0 ear/ear.swift -o "$1"
