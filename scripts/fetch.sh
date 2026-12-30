# For the get-*.sh scripts: fetch SUMS FOLDER downloads the files listed in SUMS (checksum and name) that
# aren't in FOLDER yet, and checks them all. The script says where from with a function, address_of FILE.
fetch() {
    mkdir -p "$2"
    while read -r sum f; do
        if [ ! -f "$2/$f" ]; then
            echo "downloading $f"
            curl -fL --retry 3 -C - --progress-bar --create-dirs -o "$2/$f.part" "$(address_of "$f")"
            mv "$2/$f.part" "$2/$f"
        fi
        echo "$sum  $2/$f" | shasum -a 256 -c - || {
            case $2 in build/*) rm -f "$2/$f"; echo "$f was damaged. Run this again to download it again." >&2 ;; esac
            exit 1
        }
    done < "$1"
}
