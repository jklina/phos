#!/bin/sh
# Builds, packages, signs and opens build/Safelight.app.
#   scripts/run.sh               build and open
#   scripts/run.sh --build-only  stop after signing
#   scripts/run.sh -- ARGS...    pass ARGS to the app
# SAFELIGHT_SIGN_ID picks the certificate; by default the first valid one is used.
# Always sign with the same one, or macOS asks for Photos access again.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
app=build/Safelight.app
open_app=1
if [ "${1:-}" = "--build-only" ]; then open_app=0; shift; fi
if [ "${1:-}" = "--" ]; then shift; fi

mkdir -p build
[ -f native/search-model/Search-merges.txt ] || scripts/get-search-model.sh
[ -f native/repair-model/Repair-LICENSE.txt ] || scripts/get-repair-model.sh
[ -f native/face-model/Face-LICENSE.txt ] || scripts/get-face-model.sh
scripts/build-fill.sh || echo "run.sh: safelight-fill couldn't be built; Generate in Repair is an older build or missing" >&2
# One after the other: both write the same build cache.
blood build safelight.main -o build/safelight-bin
blood build safelight.helper.main -o build/safelight-mcp-bin

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp build/safelight-bin "$app/Contents/MacOS/Safelight"
cp build/safelight-mcp-bin "$app/Contents/MacOS/safelight-mcp"
cp native/Info.plist "$app/Contents/Info.plist"
cp native/Safelight.icns "$app/Contents/Resources/Safelight.icns"
cp -R native/depth-model/ "$app/Contents/Resources/"
cp -R native/search-model/ "$app/Contents/Resources/"
cp -R native/repair-model/ "$app/Contents/Resources/"
cp -R native/face-model/ "$app/Contents/Resources/"
cp -R native/pet-model/ "$app/Contents/Resources/"
if [ -f build/fill/Resources/Fill-LICENSES.txt ]; then   # written last
    cp -R build/fill/MacOS/ "$app/Contents/MacOS/"
    cp -R build/fill/Resources/ "$app/Contents/Resources/"
fi

id=${SAFELIGHT_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/^ *1\)/ {print $2}')}
[ -n "$id" ] || { echo "run.sh: no code signing certificate found" >&2; exit 1; }
codesign --force --sign "$id" "$app/Contents/MacOS/safelight-mcp"
[ ! -f "$app/Contents/MacOS/safelight-fill" ] || codesign --force --sign "$id" "$app/Contents/MacOS/safelight-fill"
codesign --force --sign "$id" "$app"
codesign --verify --strict "$app"
echo "built and signed $app"
[ -f "$HOME/Library/Application Support/Safelight/fill-model/vae.safetensors" ] || echo "Generate in Repair needs scripts/get-fill-model.sh once, an 8 GB download"

if [ "$open_app" = 1 ]; then
    if [ $# -gt 0 ]; then open -n "$app" --args "$@"; else open "$app"; fi
fi
