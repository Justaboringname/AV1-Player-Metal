# AV1 Player

_Last updated: 2026-12-27_

One macOS app that downloads YouTube videos, keeps them in a library and plays them, up to 8K60 HDR on Macs without
an AV1 hardware decoder. Swift and SwiftUI, with dav1d and Metal for decoding. Features, build steps and how the
decoder works: `README.md`.

- `Sources/App`: window, library, downloads. `Sources/Playback`: engines and the clock. `Sources/Media`: reading files.
  `Sources/Codec`: dav1d wrapper and Metal shaders. `Patches`: changes to dav1d 1.5.4.
- Read `docs/DESIGN.md` before changing anything the user sees.
- The interface is in Simplified Chinese; code, comments and commits are in English. Both READMEs change together.

## Rules

- `~/Library/Application Support/AV1 Player/Library` holds the owner's films. No test or trial run may touch it.
  Deleting goes to the Trash, and an unreadable index is kept, never overwritten.
- The YouTube login is read right before a download and deleted afterwards in every case. Never log it or copy it.
- `/Applications/YouTube8K.app` has Full Disk Access through its signature. Do not re-sign or rebuild it.
- GPU and CPU decoding must stay bit-identical; `test.sh` compares them.

## Check a change

`zsh test.sh`, then the real app with the `verify` skill in `.claude/skills/verify` (other agents: follow its
`SKILL.md`). It runs hidden, muted and with a library of its own.

## Learned the hard way

- `videoPackets` always starts at a keyframe. AVAssetReader started between two keyframes drops samples that the file
  marks as disposable, and ffmpeg with SVT-AV1 marks some of them wrongly.
- Shaders are compiled at run time, and a failure falls back to the CPU without a word. build.sh therefore compiles
  them once first.
- dav1d's large buffers come from mmap, because malloc keeps hundreds of MB after a film is closed.
- The GPU uses power mostly for being woken up. Put work into fewer, larger command buffers; thread counts, QoS and
  efficiency cores changed nothing. 8-bit 4K60 stays at about 22 W either way.
- `Process.waitUntilExit()` can miss the end of a process and wait forever. Use `terminationHandler`.
- `actool` accepts absolute paths only.
- SwiftUI ignores clicks on whatever lies within a scroll view's `contentMargins`. Use padding inside the content.
- `scrollPosition(id:)` drops a change that comes while the view still scrolls, and `LazyHStack` misplaces its views
  when the spacing is negative. The row of films therefore scrolls to distances it works out itself.
