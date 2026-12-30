#!/bin/sh
# Downloads the model that tells people apart, about 130 MB, checks it and puts it
# in native/face-model/, which isn't in git. run.sh calls this when it is missing.
#   scripts/get-face-model.sh [FOLDER]   take the files from FOLDER when they are already there
set -eu
cd "$(dirname "$0")/.."
to=native/face-model
got=${1:-build/face-download}
. scripts/fetch.sh
address_of() { echo "https://huggingface.co/TechnoThinker/visuals-models-open/resolve/088be66b0bd93bc60d3432bd3da1324d3ce89042/$1"; }
fetch native/face-model.sha256 "$got"
mkdir -p "$to"
xcrun coremlc compile "$got/auraface_v1.mlpackage" "$to" > /dev/null
rm -rf "$to/Face.mlmodelc"
mv "$to/auraface_v1.mlmodelc" "$to/Face.mlmodelc"
cp native/Face-LICENSE.txt "$to/"   # last: run.sh takes it as the sign that all is there
[ "$got" != build/face-download ] || rm -rf build/face-download
echo "the face model is in $to"
