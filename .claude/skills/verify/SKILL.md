---
name: verify
description: "Check a change to AV1 Player by running the real app, hidden and muted, and trying to break it. Use before committing any change to Sources, Patches, Scripts, build.sh or the app's behavior, but not for docs alone."
---

Tests passing is not enough: start the app, use what changed, and look at it. The owner is working on this
Mac meanwhile, so nothing may appear on screen, make a sound, or touch the real library.

## Rules

- Never open `.build/AV1 Player.app` and never use `open -a "AV1 Player"` for a check. Both use the real
  library in `~/Library/Application Support/AV1 Player`. `drive.sh` starts a separate program with its own
  home folder, library, settings and a stand-in for yt-dlp.
- Small clips first. Use an 8K film only for changes in `Sources/Codec`, `Sources/Media`, `Sources/Playback`
  or `Patches`; one at a time, after `memory_pressure` shows at least 40% free. Each run takes 2 to 5 GB.
- A real download needs the network, and a login if YouTube asks for one. Ask the owner first.

## 1. Tests

`zsh test.sh` takes about 75 seconds. Run it in the background and go on with step 2 once
`.build/clips/hdr10.mp4` exists. For decoding and playback changes, add an 8K film: `zsh test.sh FILE`.

If build.sh reports that meson is missing, it only has to be on PATH; it is not used unless dav1d changes.

## 2. The app

```sh
d() { zsh .claude/skills/verify/drive.sh "$@"; }   # without arguments it lists its commands
d build && d start
d send bringin "$PWD/.build/clips/hdr10.mp4"; d until '"hdr10"'
d send play; d until "playing true"; sleep 1; d stats     # time moves on, dropped stays 0
d send key space; d until "playing false"
d send key escape; sleep 1; d shot .build/verify/library.png     # then look at the picture
```

`send` takes the commands in `Tests/InterfaceRemote.swift`. Add one there when a change cannot be reached.
Wait a second after an action before `shot`, or it shows the middle of an animation. The library shows only
posters, because nobody looks at the hidden window; `browse on` plays what is behind them.

## 3. Try to break it

Use what the change touches, then its neighbors:

| Changed | Try |
| --- | --- |
| Adding films | the same file twice; two films with the same `[Official-MV]` at the end; an empty or cut-off file; a very long name |
| Downloads | `d hold`, then cancel, start the same film again, queue others, `quit` or `kill` half way and `start`; `d calls` shows what yt-dlp was asked; `touch .build/verify/stage/refuse` for the login error; 60 downloads in a row |
| Library files | `quit`, damage `library.json`, a `film.json` or both, `start` |
| Playback | seek past both ends, `skip` many times quickly, `speed 2`, close while it is still opening, play the next film at once |
| The row of films | `click X Y` (points from the top left) on the next card, on the edge of the one before and on the selected one, `click X Y 2`; `wheel X Y -300`, also with a key or a click right after it. The row must stop at the selected card |
| Views | `size 860 540` and `size 1900 1000`; no films, one, and many; a long title |

The clips have no sound. To check volume or mute, make one with ffmpeg's `anullsrc`, so nothing is ever heard.
Films with a made-up YouTube ID get their picture only after 10 seconds, when the app stops waiting for YouTube.

## 4. Finish

- `d quit`, then `d reset`. Leave no `AV1PlayerRemote` running.
- Say what you ran, what it showed, and what you did not check. If it did not build or start, give the error.
- For a bug, first make a test in `Tests/` fail, then fix it.
