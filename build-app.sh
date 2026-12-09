#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
destination="${1:-$project/dist}"
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
build="$project/.build"
compiler_args=(-O -swift-version 5 -module-name TVRemote -module-cache-path "$build/compiler-cache")
if [[ "${TV_REMOTE_NESTED_SANDBOX:-}" == "off" ]]; then
    compiler_args+=(-Xfrontend -disable-sandbox)
fi

build_binary() {
    swiftc "${compiler_args[@]}" -target "$1-apple-macosx14.0" \
        "$project"/Sources/TVRemote/*.swift -o "$2"
}

stage="$(mktemp -d "$destination/.tv-remote.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

app="$stage/TV Remote.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
if [[ "${2:-}" == "--universal" ]]; then
    build_binary arm64 "$stage/TVRemote-arm64"
    build_binary x86_64 "$stage/TVRemote-x86_64"
    lipo -create "$stage/TVRemote-arm64" "$stage/TVRemote-x86_64" -output "$app/Contents/MacOS/TVRemote"
else
    build_binary "$(uname -m)" "$app/Contents/MacOS/TVRemote"
fi
install -m 644 "$project/Support/Info.plist" "$app/Contents/Info.plist"
swift -module-cache-path "$build/icon-cache" "$project/Support/DrawIcon.swift" "$app/Contents/Resources/TVRemote.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -e "$destination/TV Remote.app" ]]; then
    echo "Choose an empty output directory or move the existing TV Remote.app." >&2
    exit 1
fi
mv "$app" "$destination/"
