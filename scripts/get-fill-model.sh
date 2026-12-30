#!/bin/sh
# Downloads the large model for the Repair tool, FLUX.2 klein 4B (Apache 2.0), about 7.9 GB, checks it and
# puts it where Safelight looks: ~/Library/Application Support/Safelight/fill-model/.
#   scripts/get-fill-model.sh [FOLDER]   take the files from FOLDER, laid out as they come, when they are there
set -eu
cd "$(dirname "$0")/.."
to="$HOME/Library/Application Support/Safelight/fill-model"
got=${1:-build/fill-download}
from=https://huggingface.co/black-forest-labs/FLUX.2-klein-4B/resolve/e7b7dc27f91deacad38e78976d1f2b499d76a294
sums=$PWD/native/fill-model.sha256
mkdir -p "$got"
while read -r _ f; do
    [ -f "$got/$f" ] && continue
    echo "downloading $f"
    curl -fL --retry 3 -C - --progress-bar --create-dirs -o "$got/$f.part" "$from/$f"
    mv "$got/$f.part" "$got/$f"
done < "$sums"
(cd "$got" && shasum -a 256 -c "$sums")
mkdir -p "$to"
# Clones: they take no more room.
cp -c "$got/LICENSE.md" "$to/LICENSE.md"
cp -c "$got/transformer/diffusion_pytorch_model.safetensors" "$to/transformer.safetensors"
cp -c "$got/vae/diffusion_pytorch_model.safetensors" "$to/vae.safetensors"   # last: the sign that all is there
[ "$got" != build/fill-download ] || rm -rf build/fill-download
echo "the model is in $to"
