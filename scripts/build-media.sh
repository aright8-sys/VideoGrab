#!/bin/bash
# Build the arm64 FFmpeg helper and collect license texts and corresponding source archives.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
cache="$root/.build/oss"
mkdir -p "$cache/src" "$cache/licenses" Resources/bin
if [[ "$(uname -m)" != arm64 ]]; then echo "Apple Silicon required" >&2; exit 1; fi
# Autotools and FFmpeg need a prefix without whitespace.
work="$(mktemp -d /tmp/vg-media.XXXXXXXX)"
trap 'rm -rf "$work"' EXIT
cd "$work"
prefix="$work/prefix"
export MACOSX_DEPLOYMENT_TARGET=14.0
export PATH="$prefix/bin:$cache/tools/bin:$PATH"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$PKG_CONFIG_PATH"
jobs="$(sysctl -n hw.ncpu)"
if [[ ! -x "$cache/tools/bin/meson" ]]; then
    python3 -m venv "$cache/tools"
    "$cache/tools/bin/pip" install meson==1.13.0 ninja==1.13.2
fi
mkdir sources
while read -r sha name url; do
    file="$cache/src/$name"
    if ! echo "$sha  $file" | shasum -a 256 -c - >/dev/null 2>&1; then
        curl --retry 3 -fLsS "$url" -o "$work/$name"
        echo "$sha  $work/$name" | shasum -a 256 -c -
        mv "$work/$name" "$file"
    fi
    cp "$file" sources/
    tar xf "sources/$name"
done < "$root/scripts/media-sources.txt"
cp "$root"/scripts/{media-sources.txt,build-media.sh} sources/
COPYFILE_DISABLE=1 tar -czf "$cache/MediaSources.tar.gz" sources
autobuild() {
    ./configure --prefix="$prefix" --disable-shared --enable-static "$@"
    make -j"$jobs"
    make install
}
mesonbuild() {
    meson setup build --prefix="$prefix" --libdir=lib --buildtype=release --default-library=static "$@"
    meson compile -C build -j "$jobs"
    meson install -C build
}
(cd pkgconf-* && autobuild --with-pkg-config-dir="$PKG_CONFIG_PATH")
ln -sf pkgconf "$prefix/bin/pkg-config"
(cd lame-* && autobuild --build=arm-apple-darwin --disable-frontend --disable-decoder)
(cd x264-* && ./configure --prefix="$prefix" --disable-cli --enable-static --disable-opencl && make -j"$jobs" && make install)
(cd freetype-* && autobuild --with-harfbuzz=no --with-bzip2=no --with-brotli=no --with-png=no --with-zlib=no)
(cd fribidi-* && mesonbuild -Ddocs=false -Dtests=false -Dbin=false)
(cd harfbuzz-* && mesonbuild -Dauto_features=disabled -Dfreetype=enabled -Dtests=disabled -Dutilities=disabled -Ddocs=disabled)
(cd libass-* && autobuild --disable-fontconfig --disable-libunibreak)
(cd ffmpeg-* && ./configure --prefix="$prefix" --disable-autodetect --enable-gpl \
    --enable-libx264 --enable-libmp3lame --enable-libass --enable-zlib --enable-iconv \
    --enable-securetransport --enable-network --enable-videotoolbox --enable-audiotoolbox \
    --pkg-config-flags=--static --extra-cflags="-I$prefix/include" --extra-ldflags="-L$prefix/lib" \
    --extra-libs=-lc++ --disable-doc --disable-ffplay --disable-ffprobe --disable-debug && make -j"$jobs" ffmpeg)
otool -L ffmpeg-*/ffmpeg
if otool -L ffmpeg-*/ffmpeg | tail -n +2 | grep -Ev '^[[:space:]]+/(usr/lib|System/Library)/'; then
    echo "Unexpected external library" >&2; exit 1
fi
for file in ffmpeg-*/COPYING* ffmpeg-*/LICENSE.md libass-*/COPYING fribidi-*/COPYING \
            harfbuzz-*/COPYING freetype-*/{LICENSE.TXT,docs/FTL.TXT} x264-*/COPYING \
            lame-*/{COPYING,LICENSE} yt-dlp/LICENSE; do
    mkdir -p "$cache/licenses/$(dirname "$file")"
    cp "$file" "$cache/licenses/$file"
done
cp ffmpeg-*/ffmpeg "$root/Resources/bin/ffmpeg"
cd "$root"
shasum -a 256 scripts/build-media.sh scripts/media-sources.txt Resources/bin/ffmpeg > "$cache/build.sha256"
