#!/bin/zsh
# usage: zsh build.sh [codec|remote]
#   codec   stop after the decoder library, for the test scripts
#   remote  also build .build/AV1PlayerRemote, whose window is hidden and driven by scripts. See
#           Tests/InterfaceRemote.swift and .claude/skills/verify
set -euo pipefail
cd "${0:A:h}"
root="$PWD"
build="${AV1_BUILD_DIR:-$root/.build}"
export MACOSX_DEPLOYMENT_TARGET=26.0
target="arm64-apple-macosx$MACOSX_DEPLOYMENT_TARGET"
dav1d=dav1d-1.5.4
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon is required.' >&2; exit 1; }
for tool in meson ninja clang swiftc python3 iconutil patch; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
mkdir -p "$build"

# dav1d: fetch once, verify, and start from pristine sources whenever the patch changes.
archive="$build/$dav1d.tar.bz2"
if [[ ! -f "$archive" ]]; then
    curl --fail --location --retry 2 --proto '=https' \
        "https://code.videolan.org/videolan/dav1d/-/archive/1.5.4/$dav1d.tar.bz2" -o "$archive.tmp"
    mv "$archive.tmp" "$archive"
fi
echo "2abfb0c89212e6e4733a54e0ae509ec00a5b845a6360946f918806e14aedb011  $archive" | shasum -a 256 -c - >/dev/null
stamp="$(cat "$archive" "Patches/$dav1d.patch" Sources/Codec/PredictOp.h | shasum -a 256)$target"
if [[ "$(cat "$build/dav1d.stamp" 2>/dev/null)" != "$stamp" ]]; then
    rm -rf "${build:?}/${dav1d:?}" "${build:?}/build-dav" "${build:?}/dav1d.stamp"
    tar xjf "$archive" -C "$build"
    patch -p2 --fuzz=0 -d "$build/$dav1d" < "Patches/$dav1d.patch"
    meson setup "$build/build-dav" "$build/$dav1d" --buildtype=release --default-library=static \
        -Denable_tests=false -Denable_tools=false -Db_ndebug=true \
        "-Dc_args=-I'$root/Sources/Codec'" >/dev/null
    ninja -C "$build/build-dav"
    print -rn -- "$stamp" > "$build/dav1d.stamp"
fi

[[ "$build/check_shaders" -nt Scripts/check_shaders.swift ]] ||
    swiftc -target "$target" Scripts/check_shaders.swift -o "$build/check_shaders"
"$build/check_shaders" Sources/Codec
python3 Scripts/embed_shaders.py "$build/Shaders.inc" \
    deblockShader=Sources/Codec/deblock.metal packShader=Sources/Codec/pack.metal \
    predictShader=Sources/Codec/predict.metal
for file in Decoder MetalBackend; do
    clang -target "$target" -O3 -Wall -fobjc-arc -fblocks -I"$build" -I"$build/$dav1d/include" \
        -c "Sources/Codec/$file.m" -o "$build/$file.o"
done
codec=("$build/Decoder.o" "$build/MetalBackend.o" "$build/build-dav/src/libdav1d.a")
[[ "${1:-}" == codec ]] && exit 0

mkdir -p "$build/Icon.iconset"
for size in 16 32 128 256 512; do
    sips -z $size $size Assets/Icon.png --out "$build/Icon.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Assets/Icon.png --out "$build/Icon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$build/Icon.iconset" -o "$build/Icon.icns"
# The layered icon follows light and dark mode. Compiling it needs Xcode; without it, Icon.icns is used.
rm -f "$build/Assets.car"
if xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "$root/Assets/AppIcon.icon" --compile "$build" --app-icon AppIcon --platform macosx \
        --minimum-deployment-target "$MACOSX_DEPLOYMENT_TARGET" --warnings --errors \
        --output-partial-info-plist "$build/icon.plist" >/dev/null
fi
app() {
    swiftc -target "$target" -O -parse-as-library -enable-bare-slash-regex -import-objc-header Sources/Codec/Decoder.h \
        Sources/{Media,Playback,App}/*.swift "${codec[@]}" -framework Metal -framework IOSurface "$@"
}
if [[ "${1:-}" == remote ]]; then app Tests/InterfaceRemote.swift -o "$build/AV1PlayerRemote" & fi
app -o "$build/AV1Player"
[[ "${1:-}" != remote ]] || wait $!
python3 Scripts/bundle.py "$build"
