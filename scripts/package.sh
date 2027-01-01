#!/bin/sh
# Makes build/share/Phos.zip, the download on GitHub Releases, for any Mac with Apple silicon and macOS 15 or
# later. It leaves build/Phos.app alone, which may be open. Without Generate in Repair: that needs an 8 GB model.
# The app isn't notarized by Apple, so the first time macOS has to be told to open it; the note in the zip
# says how. PHOS_SIGN_ID picks the certificate, as in run.sh: it has to be of the same team every time, or
# copies out there won't take the update.
# A release on GitHub, tagged v and the version in native/Info.plist, needs all three files it makes:
#   Phos.zip         the whole app
#   Phos-update.zip  the app without its models, for copies that have the same ones
#   update.json      what Phos reads to find out about the release; native/whats-new.txt is in it
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
to=build/share
app=$to/Phos/Phos.app
[ -f native/search-model/Search-merges.txt ] || scripts/get-search-model.sh
[ -f native/repair-model/Repair-LICENSE.txt ] || scripts/get-repair-model.sh
[ -f native/face-model/Face-LICENSE.txt ] || scripts/get-face-model.sh
rm -rf "$to"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
scripts/build-title.sh "$app/Contents/Frameworks/libPhosTitle.dylib"
blood build --release phos.main -o "$app/Contents/MacOS/Phos"
blood build --release phos.helper.main -o "$app/Contents/MacOS/phos-mcp"
strip -S -x "$app/Contents/MacOS/Phos" "$app/Contents/MacOS/phos-mcp"
cp native/Info.plist "$app/Contents/Info.plist"
cp native/Phos.icns "$app/Contents/Resources/"
for m in depth search repair face pet; do cp -R "native/$m-model/" "$app/Contents/Resources/"; done
cp -R native/places/ "$app/Contents/Resources/"
cp codecs/LICENSES.txt "$app/Contents/Resources/Codecs-LICENSES.txt"
cp -R films "$app/Contents/Resources/films"   # with their licenses, which have to stay with them
cp native/share-note.txt "$to/Phos/Read me first.txt"
cp LICENSE "$to/Phos/License.txt"
xattr -cr "$app"
# Stands for the models. Only copies that have this look for updates.
models=$(cd "$app/Contents/Resources" && find . -path '*.mlmodelc/*' -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-64)
plutil -insert PhosModels -string "$models" "$app/Contents/Info.plist"

id=${PHOS_SIGN_ID:-$(security find-identity -v -p codesigning | awk '/^ *1\)/ {print $2}')}
[ -n "$id" ] || { echo "package.sh: no code signing certificate found" >&2; exit 1; }
codesign --force --sign "$id" "$app/Contents/MacOS/phos-mcp"
codesign --force --sign "$id" "$app/Contents/Frameworks/libPhosTitle.dylib"
codesign --force --sign "$id" "$app"
codesign --verify --strict --deep "$app"
ditto -c -k --norsrc --keepParent "$to/Phos" "$to/Phos.zip"
mkdir -p "$to/small/Phos"
cp -cR "$app" "$to/small/Phos/"
rm -rf "$to"/small/Phos/Phos.app/Contents/Resources/*.mlmodelc
ditto -c -k --norsrc --keepParent "$to/small/Phos" "$to/Phos-update.zip"
rm -rf "$to/small"
python3 - "$to" "$models" <<'END'
import json, os, plistlib, sys
to, models = sys.argv[1:]
about = plistlib.load(open("native/Info.plist", "rb"))
part = lambda name: {"file": name, "bytes": os.path.getsize(f"{to}/{name}")}
json.dump({"version": about["CFBundleShortVersionString"], "macos": about["LSMinimumSystemVersion"], "notes": open("native/whats-new.txt").read().strip(),
           "models": models, "small": part("Phos-update.zip"), "full": part("Phos.zip")}, open(f"{to}/update.json", "w"), indent=1)
END
for f in Phos.zip Phos-update.zip update.json; do echo "made $to/$f, $(du -h "$to/$f" | cut -f1 | tr -d ' ')"; done
