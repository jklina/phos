#!/bin/sh
# Builds what saves WebP and JPEG XL, which macOS only opens, into native/codecs/: libphoscodecs.a, its headers
# and the licenses. Downloads libwebp, libjxl and the three libraries that libjxl needs; Xcode's tools do the
# rest. Run it once on another Mac; run.sh does when it's missing. Not in git.
set -eu
cd "$(dirname "$0")/.."
to=$PWD/native/codecs
work=$PWD/build/codecs
jobs=$(sysctl -n hw.ncpu)
rm -rf "$work"
mkdir -p "$work/o" "$work/make/jxl"

get() {  # name, checksum, address
    curl -fsSL -m 300 -o "$work/$1.tgz" "$3"
    echo "$2  $work/$1.tgz" | shasum -a 256 -c - >/dev/null || { echo "build-codecs.sh: $1 isn't the file it should be" >&2; exit 1; }
    mkdir "$work/$1"
    tar xzf "$work/$1.tgz" -C "$work/$1" --strip-components 1
}
get webp 93a852c2b3efafee3723efd4636de855b46f9fe1efddd607e1f42f60fc8f2136 https://github.com/webmproject/libwebp/archive/refs/tags/v1.6.0.tar.gz
get jxl 24d18c9af2d1f5a17730b3f8d3f70a5c16e5ac303f5d9d5fe9dc00cf7ca82af2 https://github.com/libjxl/libjxl/archive/refs/tags/v0.13.0.tar.gz
# The versions libjxl 0.13.0 names in its deps.sh.
get highway 666239316815dc8c04a38e56fc9ca18a1fca6a4c46dfe774e9ec2a16c6d2a26d https://github.com/google/highway/tarball/457c891775a7397bdb0376bb1031e6e027af1c48
get brotli faa6efa5345f2a63076190f5f6e63454a881fa03696271775a30d59de7cd6e91 https://github.com/google/brotli/tarball/db24a98aed38a16de78cc05ca15cdd8dc2a0d92d
get lcms 49908a4492fe7fc886517d636474bd953ebe698d38ecd3ee5862dfa308dd43ae https://github.com/mm2/Little-CMS/archive/refs/tags/lcms2.20.tar.gz

cd "$work"
# What libjxl's own build would write.
sed 's/@JPEGXL_MAJOR_VERSION@/0/; s/@JPEGXL_MINOR_VERSION@/13/; s/@JPEGXL_PATCH_VERSION@/0/' jxl/lib/jxl/version.h.in > make/jxl/version.h
for x in JXL JXL_CMS JXL_THREADS; do
    f=$(echo $x | tr A-Z a-z)
    printf '#pragma once\n#define %s_EXPORT\n#define %s_NO_EXPORT\n#define %s_DEPRECATED\n' $x $x $x > make/jxl/${f}_export.h
done

both="-O3 -DNDEBUG -arch arm64 -mmacosx-version-min=15.0 -fvisibility=hidden -w"
list() { awk -v s="set($1" '$0 == s {on = 1; next} /^\)/ {on = 0} on && /\.cc$/ {print "jxl/lib/" $1}' jxl/lib/jxl_lists.cmake; }
{
    find webp/src webp/sharpyuv -name '*.c' | sed "s|^|webp $both -Iwebp |"
    find brotli/c/common brotli/c/enc brotli/c/dec -name '*.c' | sed "s|^|brotli $both -Ibrotli/c/include |"
    find lcms/src -name '*.c' | sed "s|^|lcms $both -Ilcms/include |"
    for f in aligned_allocator per_target print targets abort; do [ ! -f highway/hwy/$f.cc ] || echo "highway $both -std=c++17 -fno-rtti -Ihighway highway/hwy/$f.cc"; done
    for l in JPEGXL_INTERNAL_CMS_SOURCES JPEGXL_INTERNAL_DEC_SOURCES JPEGXL_INTERNAL_ENC_SOURCES JPEGXL_INTERNAL_DEC_BOX_SOURCES JPEGXL_INTERNAL_THREADS_SOURCES; do list $l; done | sort -u |
        sed "s|^|jxl $both -std=c++17 -fno-rtti -DJPEGXL_ENABLE_SKCMS=0 -DJPEGXL_ENABLE_TRANSCODE_JPEG=0 -DJPEGXL_ENABLE_BOXES=1 -DJXL_STATIC_DEFINE -DJXL_CMS_STATIC_DEFINE -DJXL_THREADS_STATIC_DEFINE -Imake -Ijxl -Ijxl/lib/include -Ihighway -Ibrotli/c/include -Ilcms/include |"
} > files
# Each line: a name, flags, and the file, which gives the object its name.
xargs -P "$jobs" -L 1 sh -c 'n=$1; shift; for f; do :; done; exec xcrun clang -c "$@" -o "o/$n-$(echo "$f" | tr / _).o"' sh < files
xcrun libtool -static -no_warning_for_no_symbols -o libphoscodecs.a o/*.o

rm -rf "$to"
mkdir -p "$to/include/webp" "$to/include/jxl"
cp webp/src/webp/encode.h webp/src/webp/decode.h webp/src/webp/types.h webp/src/webp/mux.h webp/src/webp/mux_types.h "$to/include/webp/"
cp jxl/lib/include/jxl/*.h make/jxl/*.h "$to/include/jxl/"
{
    echo "Phos saves WebP and JPEG XL files with these libraries."
    for f in webp/COPYING webp/PATENTS jxl/LICENSE jxl/PATENTS highway/LICENSE-BSD3 brotli/LICENSE lcms/LICENSE; do
        printf '\n---- %s ----\n\n' "$(echo $f | sed 's|webp/|libwebp |; s|jxl/|libjxl |; s|highway/|Highway |; s|brotli/|Brotli |; s|lcms/|Little CMS |')"
        cat $f
    done
} > "$to/Codecs-LICENSES.txt"
cp libphoscodecs.a "$to/"   # last: run.sh looks for it
echo "built $to/libphoscodecs.a"
