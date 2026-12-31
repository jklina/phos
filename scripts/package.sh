#!/bin/sh
# Makes build/share/Phos.zip, the download on GitHub Releases, for any Mac with Apple silicon and macOS 15 or
# later. It leaves build/Phos.app alone, which may be open. Without Generate in Repair: that needs an 8 GB model.
# The app isn't notarized by Apple, so the first time macOS has to be told to open it; the note in the zip
# says how. PHOS_SIGN_ID picks the certificate, as in run.sh.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
to=build/share
app=$to/Phos/Phos.app
[ -f native/search-model/Search-merges.txt ] || scripts/get-search-model.sh
[ -f native/repair-model/Repair-LICENSE.txt ] || scripts/get-repair-model.sh
[ -f native/face-model/Face-LICENSE.txt ] || scripts/get-face-model.sh
rm -rf "$to"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
blood build --release phos.main -o "$app/Contents/MacOS/Phos"
blood build --release phos.helper.main -o "$app/Contents/MacOS/phos-mcp"
strip -S -x "$app/Contents/MacOS/Phos" "$app/Contents/MacOS/phos-mcp"
cp native/Info.plist "$app/Contents/Info.plist"
cp native/Phos.icns "$app/Contents/Resources/"
for m in depth search repair face pet; do cp -R "native/$m-model/" "$app/Contents/Resources/"; done
cp native/share-note.txt "$to/Phos/Read me first.txt"
cp LICENSE "$to/Phos/License.txt"
xattr -cr "$app"

id=${PHOS_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/^ *1\)/ {print $2}')}
[ -n "$id" ] || { echo "package.sh: no code signing certificate found" >&2; exit 1; }
codesign --force --sign "$id" "$app/Contents/MacOS/phos-mcp"
codesign --force --sign "$id" "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --norsrc --keepParent "$to/Phos" "$to/Phos.zip"
echo "made $to/Phos.zip, $(du -h "$to/Phos.zip" | cut -f1 | tr -d ' ')"
