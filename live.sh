#!/bin/bash
set -eu
cd "$(dirname "$0")"
dest=".build/live"
mkdir -p "$dest"
fixture="$dest/Fixture.app"
mkdir -p "$fixture/Contents/MacOS"
common=(-swift-version 5 -target "$(uname -m)-apple-macosx15.0" -parse-as-library)
if [[ ! -f "$fixture/Contents/MacOS/Fixture" || LiveQA/Fixture.swift -nt "$fixture/Contents/MacOS/Fixture" ]]; then
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.jeochen.WFTestFixture</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundleName</key><string>WinFeel QA</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
xcrun swiftc "${common[@]}" LiveQA/Fixture.swift -o "$fixture/Contents/MacOS/Fixture"
codesign --force --sign - "$fixture"
fi
files=(LiveQA/Run.swift LiveQA/PackageDriver.swift)
for module in Window Browser Finder System Document; do
    if [[ -f "LiveQA/${module}QA.swift" ]]; then
      symbol=$(printf %s "$module" | tr '[:lower:]' '[:upper:]')
      files+=(-D "${symbol}_TEST" "LiveQA/${module}QA.swift")
    fi
done
xcrun swiftc "${common[@]}" -D LIVE_QA Sources/{Core,Input,Windows,Focus}/*.swift "${files[@]}" -o "$dest/check"
if [[ $# -gt 0 ]]; then "$dest/check" "$@"; fi
