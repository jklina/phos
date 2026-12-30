#!/bin/sh
# Builds safelight-fill, the program that runs the large model for the Repair tool, into build/fill/, laid
# out as it is in the app. run.sh calls this; it does nothing when nothing changed.
set -eu
cd "$(dirname "$0")/.."
to=build/fill
made=$to/Resources/Fill-LICENSES.txt
cache="$HOME/Library/Caches/safelight-fill"   # not in build/: it has links, which Blood refuses
if [ -f "$made" ] && [ -z "$(find native/fill scripts/build-fill.sh -newer "$made" -type f)" ]; then exit 0; fi

# MLX's code for the graphics chip, 47 MB, as Apple's MLX project builds it: compiling it here would take a
# part of Xcode that most Macs don't have. The version has to be the one in mlx-swift (mlx/version.h).
wheel=build/mlx_metal-0.32.4-py3-none-macosx_15_0_arm64.whl
sum=9f0a3cc26d89724434d9684932fc6f3e4e83669d2a895d858ed2c8a55eb84e8b
if [ ! -f "$wheel" ]; then
    mkdir -p build
    curl -fL --retry 3 --progress-bar -o "$wheel.part" "https://files.pythonhosted.org/packages/54/8c/9754dd6c4db485037f59cc8be6495738e14cdeb8bf19d5bddb5e96da890f/${wheel#build/}"
    mv "$wheel.part" "$wheel"
fi
echo "$sum  $wheel" | shasum -a 256 -c - || { rm -f "$wheel"; echo "build-fill.sh: a damaged download, removed; run this again" >&2; exit 1; }

# The older build system: the newer one insists on compiling that code.
swift build --package-path native/fill --scratch-path "$cache" -c release --build-system native --product safelight-fill --only-use-versions-from-resolved-file
bin=$(swift build --package-path native/fill --scratch-path "$cache" -c release --build-system native --show-bin-path)
version=$cache/checkouts/mlx-swift/Source/Cmlx/mlx/mlx/version.h
[ "$(awk '/_(MAJOR|MINOR|PATCH) [0-9]/ {printf "%s%s", s, $3; s="."}' "$version")" = 0.32.4 ] || { echo "build-fill.sh: MLX's version changed; get the metallib for it" >&2; exit 1; }

rm -rf "$to"
lib=$to/Resources/mlx-swift_Cmlx.bundle/Contents/Resources
mkdir -p "$to/MacOS" "$lib"
cp "$bin/safelight-fill" "$to/MacOS/"
unzip -p "$wheel" mlx/lib/mlx.metallib > "$lib/default.metallib"
cp native/fill/Fill-words.bin "$to/Resources/"
{
    echo "safelight-fill contains these, each under its own license."
    for d in "$cache"/checkouts/*; do
        for f in "$d"/LICENSE* "$d"/NOTICE*; do
            [ -f "$f" ] || continue
            printf '\n==== %s: %s ====\n\n' "$(basename "$d")" "$(basename "$f")"
            cat "$f"
        done
    done
} > "$made"   # last: the sign that all is there
echo "built $to"
