<img src="Assets/Icon.png" width="100" alt="AV1 Player icon">

# AV1 Player for Apple Silicon

[简体中文](README.zh-CN.md)

A local macOS video player with an experimental AV1 decoder path for Macs such as the M1 Pro. Open the app to choose a video, or use **Open With** in Finder to play a specific file. Playback leaves the original file untouched. The UI is in Simplified Chinese.

## Build and run

Use an Apple Silicon Mac, macOS 14 or later, and a recent Xcode Command Line Tools installation with Swift, Clang, Python 3 and the macOS SDK. Install Meson and Ninja if needed.

```sh
brew install meson ninja
zsh build.sh
open ".build/AV1 Player.app"
```

The first build downloads [dav1d 1.5.4](https://code.videolan.org/videolan/dav1d/-/tree/1.5.4), checks its SHA-256 digest, applies a patch in the build directory, and links the static decoder. The player compiles its Metal kernels at runtime. The local build is ad-hoc signed and stays under `.build/`. Copy the app to Applications if desired.

## Choose a video

Click the large cover or press Return to play the most recent video. Opening another video promotes its cover and moves the previous one to the strip below. Downloading a file alone leaves the order unchanged. Choose **打开视频…** (⌘O) or drop a video onto the window to open another file. If a file moves, select it again with ⌘O.

The app keeps up to 12 file paths and display details in local preferences. It caches small JPEG covers locally, using an already-decoded frame during custom playback or AVFoundation on the native path. A film symbol appears until a preview is available. Right-click a cover or use **…** to reveal the file in Finder, remove its history entry, or clear the list. Removing an entry clears its cached preview and keeps the original file.

| Key | Action |
| --- | --- |
| ⌘1 | Stop and return to the chooser |
| Esc | Cancel a pending file load |
| ⌘R | Reveal the current file in Finder |
| Space · ← · → | Play or pause · Back 5 seconds · Forward 5 seconds |
| F | Toggle full screen |
| ⇧F | Switch between fit and fill. Fill crops the edges. |

Controls hide after two seconds of inactivity during playback. Move the pointer to show them again. During custom AV1 playback, double-clicking the picture, pressing F and clicking the full-screen button toggle the same window. The picture stays attached to the window while the controls hide and the audio clock keeps running.

## How it works

1. AVFoundation reads one local MP4, MOV or M4V. The app prefers AVPlayer for tracks macOS reports it can play. The custom path targets 8- or 10-bit 4:2:0 AV1, primarily MP4 with AAC audio.
2. For AV1 that needs the custom path, AVAssetReader supplies compressed samples to dav1d. CPU workers handle entropy decoding, prediction, inverse transforms and reconstruction. Shared Metal buffers hold the decoded planes.
3. The [dav1d patch](Scripts/patch.py) sends eligible superblock rows to [Metal](Sources/lf10.metal) for horizontal and vertical in-loop deblocking of luma and chroma. This happens before the frame can be reused for prediction. It requires 10-bit 4:2:0, 128-pixel superblocks, width divisible by 128 and no AV1 super-resolution. CPU workers can take rows when the GPU is busy and the playback queue is low.
4. A separate Metal queue packs 10-bit samples into P010. The app sets BT.2020, HLG or PQ tags when signaled, then uses AVSampleBufferDisplayLayer on the audio player's timebase. It never re-encodes the file.

This path can use considerable CPU and memory. At 7680 × 4050, 30 buffered P010 frames alone take about 2.8 GB, plus decoder and display buffers. HDR appearance depends on the display. MKV, WebM, streaming and subtitles are outside the current scope.

## Check the output

Supply your own qualifying 10-bit AV1 MP4. No sample media is distributed.

```sh
zsh verify.sh "/path/to/video.mp4"
".build/AV1 Player.app/Contents/MacOS/AV1Player" --playback-check --file "/path/to/video.mp4" --full --regular-window
```

For a full-screen regression test, replace `--full --regular-window` in the second command with `--check-fullscreen`. Use an interactive desktop and a clip longer than 32 seconds on the custom AV1 path. The test exercises the control bar button, auto-hide, a seek to 26 seconds, pause and exit from full screen. It checks the rendering state and view hierarchy. Measure dropped frames separately.

The first command compares timestamps and SHA-256 digests of active P010 samples for up to 360 frames across CPU, Metal and mixed deblocking. It fails if the two Metal modes process no GPU rows. The second runs a muted windowed playback test. For the custom path, omit `--full` to test pause, resume and a seek to 41 seconds on a clip longer than 46 seconds. The system AVPlayer path runs a short smoke test only.

On an M1 Pro, one 209.746-second 7680 × 4050, 59.94 fps HLG clip in a 960 × 506 point window produced 12,569 submitted frames, zero application skips and zero buffer refills. The system renderer reported 10 dropped frames (0.08%). This full run used the 1.2 playback engine. Version 1.3 adds the chooser and was checked with the 360-frame comparison and the short playback test. Results vary by clip, load and display mode.

## License

[BSD 2-Clause](LICENSE). See the [dav1d license](Licenses/dav1d.txt) and attribution in the [Metal filter](Sources/lf10.metal). The build packages these notices in the app.
