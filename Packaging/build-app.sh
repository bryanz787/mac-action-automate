#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift build --disable-sandbox --configuration release --arch arm64
bin_dir=$(swift build --disable-sandbox --configuration release --arch arm64 --show-bin-path)
bundle=".build/RepeatDesk.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
install -m 755 "$bin_dir/RepeatDesk" "$bundle/Contents/MacOS/RepeatDesk"
install -m 644 Packaging/Info.plist "$bundle/Contents/Info.plist"
install -m 644 Packaging/RepeatDesk.icns "$bundle/Contents/Resources/RepeatDesk.icns"
codesign --force --sign - --identifier local.repeatdesk.RepeatDesk "$bundle"
codesign --verify --strict "$bundle"
printf 'Built %s/%s\n' "$PWD" "$bundle"
