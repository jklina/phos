#!/bin/sh
# Builds, packages, signs and opens build/Phos.app.
#   scripts/run.sh               build and open
#   scripts/run.sh --build-only  stop after signing
#   scripts/run.sh -- ARGS...    pass ARGS to the app
# PHOS_SIGN_ID picks the certificate; by default the first valid one is used.
# Always sign with the same one, or macOS asks for Photos access again.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
app=build/Phos.app
open_app=1
if [ "${1:-}" = "--build-only" ]; then open_app=0; shift; fi
if [ "${1:-}" = "--" ]; then shift; fi

mkdir -p build
[ -f native/search-model/Search-merges.txt ] || scripts/get-search-model.sh
[ -f native/repair-model/Repair-LICENSE.txt ] || scripts/get-repair-model.sh
[ -f native/face-model/Face-LICENSE.txt ] || scripts/get-face-model.sh
scripts/build-fill.sh || echo "run.sh: phos-fill couldn't be built; Generate in Repair is an older build or missing" >&2
# One after the other: both write the same build cache.
blood build phos.main -o build/phos-bin
blood build phos.helper.main -o build/phos-mcp-bin

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp build/phos-bin "$app/Contents/MacOS/Phos"
cp build/phos-mcp-bin "$app/Contents/MacOS/phos-mcp"
cp native/Info.plist "$app/Contents/Info.plist"
cp native/Phos.icns "$app/Contents/Resources/Phos.icns"
cp -R native/depth-model/ "$app/Contents/Resources/"
cp -R native/search-model/ "$app/Contents/Resources/"
cp -R native/repair-model/ "$app/Contents/Resources/"
cp -R native/face-model/ "$app/Contents/Resources/"
cp -R native/pet-model/ "$app/Contents/Resources/"
cp -R native/places/ "$app/Contents/Resources/"
cp codecs/LICENSES.txt "$app/Contents/Resources/Codecs-LICENSES.txt"
cp -R films "$app/Contents/Resources/films"   # with their licenses, which have to stay with them
mkdir "$app/Contents/Frameworks"
scripts/build-title.sh "$app/Contents/Frameworks/libPhosTitle.dylib" || { rmdir "$app/Contents/Frameworks"; echo "run.sh: events are named after place and date only; naming them by what is in their photos needs the macOS 27 SDK" >&2; }
if [ -f build/fill/Resources/Fill-LICENSES.txt ]; then   # written last
    cp -R build/fill/MacOS/ "$app/Contents/MacOS/"
    cp -R build/fill/Resources/ "$app/Contents/Resources/"
fi

id=${PHOS_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/^ *1\)/ {print $2}')}
[ -n "$id" ] || { echo "run.sh: no code signing certificate found" >&2; exit 1; }
codesign --force --sign "$id" "$app/Contents/MacOS/phos-mcp"
[ ! -d "$app/Contents/Frameworks" ] || codesign --force --sign "$id" "$app/Contents/Frameworks/libPhosTitle.dylib"
[ ! -f "$app/Contents/MacOS/phos-fill" ] || codesign --force --sign "$id" "$app/Contents/MacOS/phos-fill"
codesign --force --sign "$id" "$app"
codesign --verify --strict "$app"
echo "built and signed $app"
[ -f "$HOME/Library/Application Support/Phos/fill-model/vae.safetensors" ] || echo "Generate in Repair needs scripts/get-fill-model.sh once, an 8 GB download"

if [ "$open_app" = 1 ]; then
    if [ $# -gt 0 ]; then open -n "$app" --args "$@"; else open "$app"; fi
fi
