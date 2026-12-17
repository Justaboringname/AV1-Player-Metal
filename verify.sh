#!/bin/zsh
set -euo pipefail
[[ $# == 1 && -f "$1" ]] || { echo "Usage: zsh verify.sh /path/to/10bit-av1.mp4" >&2; exit 2; }
clip="${1:A}"
cd "${0:A:h}"
[[ -f .build/build-dav/src/libdav1d.a ]] || zsh build.sh
clang -DEXACT -DPIPE -O3 -fobjc-arc -fblocks -I.build -I.build/dav1d-1.5.4/include -c Sources/Codec.m -o .build/Verify.o
swiftc -suppress-warnings -O -import-objc-header Sources/Codec.h Tests/checksum.swift .build/Verify.o .build/build-dav/src/libdav1d.a -framework Metal -framework IOSurface -o .build/hashcheck
for mode in -1 1 2; do
    .build/hashcheck "$clip" "$mode" > ".build/check-$mode.txt"
    tail -1 ".build/check-$mode.txt"
done
python3 - <<'VERIFY'
import re
from pathlib import Path
def read(mode):
    text = Path(f".build/check-{mode}.txt").read_text()
    if mode > 0 and int(text.splitlines()[-1].split()[-1]) == 0:
        raise SystemExit("No eligible Metal rows. Check the input format and hardware.")
    return re.findall(r"^(-?[0-9]+) ([0-9a-f]{64})$", text, re.M)
cpu = read(-1)
if not cpu or cpu != read(1) or cpu != read(2):
    raise SystemExit("Frame verification failed")
print(f"Three paths matched at all {len(cpu)} timestamps.")
VERIFY
