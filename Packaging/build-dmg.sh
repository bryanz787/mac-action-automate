#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

Packaging/build-app.sh
app=.build/RepeatDesk.app
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
case "$version" in
    ''|*[!0-9.]*) echo "Invalid bundle version: $version" >&2; exit 1 ;;
esac

mkdir -p dist
work=$(mktemp -d "$PWD/dist/.repeatdesk-dmg.XXXXXX")
mountpoint="$work/mounted"
image="$work/RepeatDesk.dmg"
cleanup() {
    # Never remove the work directory while it contains a mounted volume.
    if [ -d "$mountpoint" ] && ! rmdir "$mountpoint" 2>/dev/null; then
        hdiutil detach "$mountpoint" -force || exit 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir "$work/stage" "$mountpoint"
ditto "$app" "$work/stage/RepeatDesk.app"
ln -s /Applications "$work/stage/Applications"
# Finder uses this layout for the app on the left and Applications on the right.
install -m 644 Packaging/FinderLayout.dsstore "$work/stage/.DS_Store"
hdiutil create -srcfolder "$work/stage" -format UDZO -fs HFS+ -nospotlight \
    -volname 'Drag RepeatDesk to Applications' "$image"

hdiutil verify "$image"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mountpoint" "$image"
codesign --verify --deep --strict "$mountpoint/RepeatDesk.app"
test "$(lipo -archs "$mountpoint/RepeatDesk.app/Contents/MacOS/RepeatDesk")" = arm64
test "$(readlink "$mountpoint/Applications")" = /Applications
cmp Packaging/FinderLayout.dsstore "$mountpoint/.DS_Store"
hdiutil detach "$mountpoint"

output="dist/RepeatDesk-$version-arm64.dmg"
mv -f "$image" "$output"
printf 'Built %s/%s\n' "$PWD" "$output"
