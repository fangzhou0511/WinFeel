#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
common=(-swift-version 5 -target "$(uname -m)-apple-macosx15.0" -parse-as-library)
if [[ "${1:-}" == test || "${1:-}" == preview ]]; then
  if [[ "$*" == *--bench* ]]; then common+=(-O); fi
  xcrun swiftc "${common[@]}" -D TESTING Sources/*/*.swift Tests/*/*.swift Tests/Main.swift -o .build/WinFeelTests
  .build/WinFeelTests "$@"
  exit 0
fi
app="Win手感.app"
stage="$(mktemp -d .build/package.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/$app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp Info.plist "$bundle/Contents/"
plutil -lint "$bundle/Contents/Info.plist"
xcrun swift Tools/Icon.swift "$stage/WinFeel.iconset"
iconutil -c icns "$stage/WinFeel.iconset" -o "$bundle/Contents/Resources/WinFeel.icns"
xcrun swiftc "${common[@]}" -O Sources/*/*.swift App.swift -o "$bundle/Contents/MacOS/WinFeel"
codesign --force --sign - --identifier local.jeochen.WinFeel "$bundle"
codesign --verify --strict "$bundle"
if [[ -e "$app" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == "local.jeochen.WinFeel" ]] || exit 1
  mv "$app" "$stage/previous.app"
fi
mv "$bundle" "$app"
codesign --verify --strict "$app"
printf '已生成 %s/%s\n' "$PWD" "$app"
