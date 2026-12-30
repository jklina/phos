#!/bin/sh
# Makes build/share/Safelight.zip, a copy for someone else's Mac (Apple silicon, macOS 15 or later). It leaves
# build/Safelight.app alone, which may be open. Without Generate in Repair: that needs an 8 GB model.
# The app isn't notarized by Apple, so the first time macOS has to be told to open it; the note in the zip
# says how. SAFELIGHT_SIGN_ID picks the certificate, as in run.sh.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
to=build/share
app=$to/Safelight/Safelight.app
[ -f native/search-model/Search-merges.txt ] || scripts/get-search-model.sh
[ -f native/repair-model/Repair-LICENSE.txt ] || scripts/get-repair-model.sh
[ -f native/face-model/Face-LICENSE.txt ] || scripts/get-face-model.sh
rm -rf "$to"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
blood build --release safelight.main -o "$app/Contents/MacOS/Safelight"
blood build --release safelight.helper.main -o "$app/Contents/MacOS/safelight-mcp"
strip -S -x "$app/Contents/MacOS/Safelight" "$app/Contents/MacOS/safelight-mcp"
cp native/Info.plist "$app/Contents/Info.plist"
cp native/Safelight.icns "$app/Contents/Resources/"
for m in depth search repair face pet; do cp -R "native/$m-model/" "$app/Contents/Resources/"; done
cp native/share-note.txt "$to/Safelight/Read me first.txt"
xattr -cr "$app"

id=${SAFELIGHT_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/^ *1\)/ {print $2}')}
[ -n "$id" ] || { echo "package.sh: no code signing certificate found" >&2; exit 1; }
codesign --force --sign "$id" "$app/Contents/MacOS/safelight-mcp"
codesign --force --sign "$id" "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --norsrc --keepParent "$to/Safelight" "$to/Safelight.zip"
echo "made $to/Safelight.zip, $(du -h "$to/Safelight.zip" | cut -f1 | tr -d ' ')"
