<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/readme/hero-dark.svg">
  <img src="Assets/readme/hero-light.svg" width="100%" alt="AV1 Player, a macOS app for Apple Silicon. Download, keep and play YouTube, up to 8K60 HDR with no AV1 hardware decoder. dav1d on the CPU does entropy decoding, intra prediction and transforms; Metal on the GPU does inter prediction, deblocking and P010 packing; both write into one picture.">
</picture>

<br>

[![License: BSD 2-Clause](https://img.shields.io/badge/license-BSD%202--Clause-788c5d?style=flat-square)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-788c5d?style=flat-square)
![Swift · Metal](https://img.shields.io/badge/code-Swift%20%C2%B7%20Metal-788c5d?style=flat-square)
![AV1 up to 8K60 HDR](https://img.shields.io/badge/AV1-8K60%20HDR-d97757?style=flat-square)

**English** · [简体中文](README.zh-CN.md)

</div>

_Last updated: 2026-12-26_

<img src="Assets/Icon.png" width="112" align="right" alt="AV1 Player icon">

**AV1 Player** is one app that downloads YouTube videos, keeps them in a library and plays them. Paste a link and the film is saved in the best quality available, up to 8K HDR. Slide through the library, pause on a film to preview it, press Return to play. Macs without an AV1 hardware decoder (M1 and M2 families) play 8K60 too, with the work split between dav1d and Metal. The interface is in Simplified Chinese.

## Build

You need Apple Silicon, macOS 26 or later, and Xcode 26 or its command line tools.

```sh
brew install meson ninja yt-dlp ffmpeg
zsh build.sh
open ".build/AV1 Player.app"
```

meson and ninja are only used for building. yt-dlp and ffmpeg do the downloading; local videos play without them. The first build downloads [dav1d 1.5.4](https://code.videolan.org/videolan/dav1d/-/tree/1.5.4) and checks its SHA-256 digest. The app is ad-hoc signed. Without the full Xcode, the icon does not change with light and dark mode.

## Use

- **Download**: paste a link into the field at the top right, or drop it on the window. With a link selected in another app, use Services > 用 AV1 Player 下载. Unfinished downloads continue at the next launch. When the YouTube8K helper is installed, downloads use its yt-dlp and the Safari login it reads, and its Safari service hands videos to this app.
- **Add videos you have**: click + and choose files or a folder. 移入 moves them into the library. 拷贝 keeps the originals and takes almost no extra space on the same APFS volume. MP4, MOV and M4V are supported.
- **Delete**: files go to the Trash.

Films live in `~/Library/Application Support/AV1 Player/Library`, one folder each.

| Key | Library | Player |
| --- | --- | --- |
| ← → | Previous, next film | Back, forward 10 seconds |
| Space | Play | Play, pause |
| Return | Play | |
| ↑ ↓ | | Volume |
| F, M, Z | | Full screen, mute, fill the screen |
| Esc | | Leave full screen, or return to the library |

## How it decodes

AVPlayer plays everything macOS can decode. Other AV1 takes this path:

1. AVFoundation extracts the compressed samples. dav1d does entropy decoding, intra prediction and inverse transforms on the CPU.
2. While each row is parsed, the [dav1d patch](Patches/dav1d-1.5.4.patch) records its translational inter prediction. Once the references are ready, [Metal](Sources/Codec/predict.metal) writes the result straight into the picture, and dav1d adds the residual.
3. [In-loop deblocking](Sources/Codec/deblock.metal) and [P010 packing](Sources/Codec/pack.metal) run on the GPU as well. Rows from several frames share one command buffer, and no decoder thread waits for it.
4. An `AVSampleBufferRenderSynchronizer` is the only clock. Sound and picture both follow it.

GPU prediction and deblocking apply to 8-bit and 10-bit 4:2:0, with results bit-identical to the CPU. 4:4:4 and 12-bit are not supported.

The player does only the work that can be seen. When half the width and height is all the screen can show, as with 8K on a 4K display, pictures are scaled while they are packed. A covered window stops decoding and keeps the sound. The backdrop of the library plays half a minute of the film in up to 4K HEVC, which every Mac decodes in hardware. `ffmpeg` cuts it out in the background, in up to 95 MB per film; H.264 and HEVC films need none and play themselves. The slider uses a small copy of the whole film, which comes with the download or is made the same way.

One 7680 × 4050, 59.94 fps HLG film on an M1 Pro with 16 GB, scaled for a 4K display:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/readme/power-dark.svg">
  <img src="Assets/readme/power-light.svg" width="100%" alt="Version 1.3 against version 2.1 on that film. Whole Mac: 42.5 W to 30.4 W. CPU: 6.0 to 2.9 cores. Memory: 6.7 GB to 2.0 GB.">
</picture>

| | Version 1.3 | Version 2.1 |
| --- | --- | --- |
| Whole Mac, 11.6 W when idle | 42.5 W | 30.4 W |
| CPU | 6.0 cores | 2.9 cores |
| Memory | 6.7 GB | 2.0 GB |
| Memory after closing the film | | 0.1 GB |

The windows were hidden during these measurements, so the cost of putting pictures on the screen is not included. 8-bit 4K60 needs about 22 W in either version: there the GPU saves the CPU about as much as it uses itself.

## Test

```sh
zsh test.sh "/path/to/8k.mp4"
```

The script tests the library and the downloads with stand-ins for yt-dlp, the Safari login, the network and the Trash, so your own library is never touched. Then it compares every sample of CPU, GPU and mixed decoding, and checks pausing, seeking, speed changes and replaying. Tests are muted and show no window.

## License

[BSD 2-Clause](LICENSE). See the [dav1d license](Licenses/dav1d.txt) and the attribution in the [Metal filter](Sources/Codec/deblock.metal). The build packages these notices in the app. Only download videos you have the right to keep.
