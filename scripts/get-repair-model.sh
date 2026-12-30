#!/bin/sh
# Downloads the model that fills in what the Repair tool takes away, about 216 MB, checks it and puts it
# in native/repair-model/, which isn't in git. run.sh calls this when it is missing.
#   scripts/get-repair-model.sh [FOLDER]   take the files from FOLDER when they are already there
set -eu
cd "$(dirname "$0")/.."
to=native/repair-model
got=${1:-build/repair-download}
. scripts/fetch.sh
address_of() { echo "https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/418f306092118b5d886d12d93a7f424823dd12b1/$1"; }
fetch native/repair-model.sha256 "$got"
mkdir -p "$to"
xcrun coremlc compile "$got/LaMa.mlpackage" "$to" > /dev/null
rm -rf "$to/Repair.mlmodelc"
mv "$to/LaMa.mlmodelc" "$to/Repair.mlmodelc"
cp native/Repair-LICENSE.txt "$to/"   # last: run.sh takes it as the sign that all is there
[ "$got" != build/repair-download ] || rm -rf build/repair-download
echo "the repair model is in $to"
