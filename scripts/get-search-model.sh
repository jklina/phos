#!/bin/sh
# Downloads the model that finds photos by what is in them, about 200 MB, checks it and puts it in
# native/search-model/, which isn't in git. run.sh calls this when it is missing.
#   scripts/get-search-model.sh [FOLDER]   take the files from FOLDER when they are already there
set -eu
cd "$(dirname "$0")/.."
to=native/search-model
got=${1:-build/search-download}
apple=https://huggingface.co/apple/coreml-mobileclip/resolve/3e0a7bfb9fe83da8a3efaa3fd8f7df24214bb947
openai=https://huggingface.co/openai/clip-vit-base-patch32/resolve/3d74acf9a28c67741b2f4f2ea7635f0aaf6f0268
sums=$PWD/native/search-model.sha256
mkdir -p "$got"
while read -r _ f; do
    [ -f "$got/$f" ] && continue
    case $f in merges.txt) from=$openai ;; *) from=$apple ;; esac
    echo "downloading $f"
    curl -fL --retry 3 --progress-bar --create-dirs -o "$got/$f.part" "$from/$f"
    mv "$got/$f.part" "$got/$f"
done < "$sums"
(cd "$got" && shasum -a 256 -c "$sums")
mkdir -p "$to"
for kind in image text; do
    xcrun coremlc compile "$got/mobileclip_s2_$kind.mlpackage" "$to" > /dev/null
    rm -rf "$to/Search-$kind.mlmodelc"
    mv "$to/mobileclip_s2_$kind.mlmodelc" "$to/Search-$kind.mlmodelc"
done
cp native/Search-LICENSE.txt "$to/"
cp "$got/merges.txt" "$to/Search-merges.txt"   # last: run.sh takes it as the sign that all is there
echo "the search model is in $to"
