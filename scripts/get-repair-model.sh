#!/bin/sh
# Downloads the model that fills in what the Repair tool takes away, about 216 MB, checks it and puts it
# in native/repair-model/, which isn't in git. run.sh calls this when it is missing.
#   scripts/get-repair-model.sh [FOLDER]   take the files from FOLDER when they are already there
set -eu
cd "$(dirname "$0")/.."
to=native/repair-model
got=${1:-build/repair-download}
from=https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/418f306092118b5d886d12d93a7f424823dd12b1
sums=$PWD/native/repair-model.sha256
mkdir -p "$got"
while read -r _ f; do
    [ -f "$got/$f" ] && continue
    echo "downloading $f"
    curl -fL --retry 3 --progress-bar --create-dirs -o "$got/$f.part" "$from/$f"
    mv "$got/$f.part" "$got/$f"
done < "$sums"
(cd "$got" && shasum -a 256 -c "$sums")
mkdir -p "$to"
xcrun coremlc compile "$got/LaMa.mlpackage" "$to" > /dev/null
rm -rf "$to/Repair.mlmodelc"
mv "$to/LaMa.mlmodelc" "$to/Repair.mlmodelc"
cp native/Repair-LICENSE.txt "$to/"   # last: run.sh takes it as the sign that all is there
echo "the repair model is in $to"
