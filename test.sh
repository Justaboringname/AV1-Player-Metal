#!/bin/zsh
# usage: zsh test.sh [CLIP]
# Tests the library and the downloads, compares GPU and CPU decoding sample by sample and drives the
# playback engine. Tests run muted and without visible windows. CLIP should be a large AV1 file, such
# as 8K from YouTube. Small clips for special cases are generated when ffmpeg with SVT-AV1 is installed.
set -euo pipefail
cd "${0:A:h}"
[[ $# == 0 || -f "$1" ]] || { echo "No such file: $1" >&2; exit 2; }
clip="${1:+${1:A}}"
build="${AV1_BUILD_DIR:-$PWD/.build}"
zsh build.sh codec
codec=("$build/Decoder.o" "$build/MetalBackend.o" "$build/build-dav/src/libdav1d.a")
for test in DecoderCheck PlaybackCheck; do
    swiftc -target arm64-apple-macosx26.0 -O -parse-as-library -import-objc-header Sources/Codec/Decoder.h \
        Sources/{Media,Playback}/*.swift Tests/$test.swift "${codec[@]}" \
        -framework Metal -framework IOSurface -o "$build/$test"
done
swiftc -target arm64-apple-macosx26.0 -enable-bare-slash-regex Sources/Media/MediaSource.swift \
    Sources/App/{YouTube,LoginHelper}.swift Tests/LinkCheck/main.swift -o "$build/LinkCheck"
"$build/LinkCheck"
# The library and the downloads, with stand-ins for yt-dlp, the login, the network and the Trash.
swiftc -target arm64-apple-macosx26.0 -parse-as-library -enable-bare-slash-regex Sources/Media/MediaSource.swift \
    Sources/App/{LibraryStore,DownloadCenter,PreviewMaker,YouTube}.swift Tests/LibraryCheck.swift -o "$build/LibraryCheck"
CFFIXED_USER_HOME="$build/library-check" "$build/LibraryCheck"

if [[ -n "$clip" ]]; then
    "$build/DecoderCheck" "$clip" 360 --require-metal
    "$build/PlaybackCheck" "$clip"
fi
if command -v ffmpeg >/dev/null && ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libsvtav1; then
    clips="$build/clips"
    mkdir -p "$clips"
    make_clip() {  # name, size, pixel format, SVT-AV1 parameters
        [[ -f "$clips/$1.mp4" ]] || SVT_LOG=1 ffmpeg -v error -f lavfi -i "testsrc2=s=${2}:r=30:d=6" -pix_fmt "$3" \
            -c:v libsvtav1 -preset 10 -svtav1-params "$4" "$clips/$1.mp4"
    }
    make_clip hdr10 1280x720 yuv420p10le "color-primaries=9:transfer-characteristics=16:matrix-coefficients=9"
    make_clip sd 720x480 yuv420p "color-primaries=6:transfer-characteristics=6:matrix-coefficients=6"
    make_clip odd 1279x719 yuv420p10le "scd=0"
    for name in hdr10 sd odd; do
        "$build/DecoderCheck" "$clips/$name.mp4" 120
        "$build/PlaybackCheck" "$clips/$name.mp4" | tail -1
    done
fi
echo "All tests passed."
