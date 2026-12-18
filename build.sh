#!/bin/zsh
set -euo pipefail
root="${0:A:h}"
cd "$root"
mkdir -p .build
export MACOSX_DEPLOYMENT_TARGET=14.0
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon is required.' >&2; exit 1; }
for tool in meson ninja clang swift swiftc python3 iconutil; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
(
    cd .build
    archive=dav1d-1.5.4.tar.bz2
    if [[ ! -f "$archive" ]]; then
        curl --fail --location --retry 2 --proto '=https' \
            "https://code.videolan.org/videolan/dav1d/-/archive/1.5.4/$archive" -o "$archive.tmp"
        mv "$archive.tmp" "$archive"
    fi
    echo "2abfb0c89212e6e4733a54e0ae509ec00a5b845a6360946f918806e14aedb011  $archive" | shasum -a 256 -c -
    tar xjf "$archive"
    python3 ../Scripts/patch.py
    if [[ ! -e build-dav/build.ninja ]]; then
        meson setup build-dav dav1d-1.5.4 --buildtype=release --default-library=static \
            -Denable_tests=false -Denable_tools=false -Db_ndebug=true
    fi
    ninja -C build-dav -j 6
)
python3 - <<'HEADER'
from pathlib import Path
import json
kernel = Path('Sources/lf10.metal').read_text()
Path('.build/LF.inc').write_text(kernel[:kernel.index('#include')] + 'static NSString *lfKernel=@' + json.dumps(kernel) + ';\n')
HEADER
swiftc -O Scripts/icon.swift -o .build/draw-icon
.build/draw-icon .build/Glass.iconset
iconutil -c icns .build/Glass.iconset -o .build/Glass.icns
clang -DPIPE -O3 -fobjc-arc -fblocks -I.build -I.build/dav1d-1.5.4/include -c Sources/Codec.m -o .build/Codec.o
swiftc -O -suppress-warnings -parse-as-library -import-objc-header Sources/Codec.h \
    Sources/Render.swift Sources/Viewer.swift Sources/Library.swift Sources/Preview.swift Sources/PlaybackBar.swift .build/Codec.o \
    .build/build-dav/src/libdav1d.a -framework Metal -framework IOSurface -o .build/AV1Player
python3 Scripts/bundle.py
