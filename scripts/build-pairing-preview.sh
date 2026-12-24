#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?Supply a new absolute .app path}
[[ "$app" == /*.app && ! -e "$app" ]] || exit 1
target="$PWD/runtime/target/preview"
cargo build -q --offline --locked --manifest-path runtime/Cargo.toml -p harness-runtime --features pairing-preview --bin harness-runtime --target-dir "$target"
opts=(--package-path clients/apple --scratch-path clients/apple/.build/preview -Xswiftc -DABYA_PAIRING_PREVIEW)
swift build "${opts[@]}" --product HarnessMacApp -q
bin=$(swift build "${opts[@]}" --show-bin-path)
mkdir "$app"
mkdir -p "$app/Contents/"{MacOS,Helpers}
cp "$bin/HarnessMacApp" "$app/Contents/MacOS/"
cp "$target/debug/harness-runtime" "$app/Contents/Helpers/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.abya.wifi-preview</string>
<key>CFBundleExecutable</key><string>HarnessMacApp</string>
<key>CFBundleName</key><string>abya Wi-Fi Preview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>NSLocalNetworkUsageDescription</key><string>Share the sample walk with your approved iPhone over private Wi-Fi.</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
