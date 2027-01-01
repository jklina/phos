#!/bin/sh
# Builds build/ios/Phos.app for the iOS simulator, and opens it in a simulator named "Phos", made on first use.
#   scripts/run-ios.sh               build and open
#   scripts/run-ios.sh --build-only  stop after building
#   scripts/run-ios.sh -- ARGS...    pass ARGS to the app, such as -stock "$PWD/mockups/assets/stock.tsv"
# PHOS_SIM names another simulator. A real iPhone needs signing by an Apple account, which this doesn't do.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/bin:$PATH"
out=build/ios
app=$out/Phos.app
open_app=1
if [ "${1:-}" = "--build-only" ]; then open_app=0; shift; fi
if [ "${1:-}" = "--" ]; then shift; fi

mkdir -p "$out/obj"
[ -f native/repair-model/Repair-LICENSE.txt ] || scripts/get-repair-model.sh
# A build cache of its own, so that the Mac app isn't built anew every time.
blood --db "$out/db" build . --emit staticlib --target ios-sim-arm64 --emit-header "$out/BloodApp.h" -o "$out/libphos.a"

# Blood's ui package draws with Metal; its source is where Blood keeps packages.
ui=$(for d in "$HOME"/.cache/blood/v1/pkgs/*/; do [ -f "$d/ios/surface.blood" ] && [ -f "$d/mac/metal_mac.m" ] && ls -dt "$d"; done | head -1)
[ -n "$ui" ] || { echo "run-ios.sh: the source of Blood's ui package wasn't found" >&2; exit 1; }
min=18.0
cc="xcrun --sdk iphonesimulator clang -target arm64-apple-ios$min-simulator -fobjc-arc -O2 -Inative -I$out -I$ui -I${ui}mac"
pids=
for f in native/ios/host native/ios/phos_ios native/events native/shared native/library native/render native/depth native/search native/faces native/title native/repair native/export native/codecs "${ui}mac/metal_mac"; do
    std=; case $f in *metal_mac) std=-std=c23;; esac
    $cc $std -c "$f.m" -o "$out/obj/$(basename "$f").o" & pids="$pids $!"
done
for p in $pids; do wait "$p"; done

rm -rf "$app"
mkdir -p "$app"
frameworks=; for f in UIKit AVFoundation CoreGraphics CoreImage CoreML CoreText CoreVideo Foundation ImageIO IOSurface Metal Photos QuartzCore Security UniformTypeIdentifiers Vision; do frameworks="$frameworks -framework $f"; done
$cc "$out"/obj/*.o "$out/libphos.a" $frameworks -lc++ -o "$app/Phos"
cp native/ios/Info.plist "$app/"
cp -R native/depth-model/ native/repair-model/ native/places/ "$app/"
cp codecs/LICENSES.txt "$app/Codecs-LICENSES.txt"
codesign --force --sign - "$app"
echo "built $app"
[ "$open_app" = 1 ] || exit 0

sim=${PHOS_SIM:-Phos}
id_of() { xcrun simctl list devices available | sed -n "s/^ *$sim (\([0-9A-F-]*\)) .*/\1/p" | head -1; }
id=$(id_of)
if [ -z "$id" ]; then
    [ "$sim" = Phos ] || { echo "run-ios.sh: no simulator named $sim" >&2; exit 1; }
    xcrun simctl create Phos "iPhone 17 Pro" >/dev/null
    id=$(id_of)
fi
xcrun simctl bootstatus "$id" -b >/dev/null
# Xcode 27 shows simulators in Device Hub, earlier ones in Simulator.
xcode=$(xcode-select -p)
if [ -d "$xcode/Applications/Simulator.app" ]; then open "$xcode/Applications/Simulator.app" --args -CurrentDeviceUDID "$id"; else open "$xcode/../Applications/DeviceHub.app"; fi
xcrun simctl install "$id" "$app"
xcrun simctl launch --terminate-running-process "$id" local.phos.ios "$@"
