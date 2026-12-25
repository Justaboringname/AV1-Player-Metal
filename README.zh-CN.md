<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/readme/hero-dark.svg">
  <img src="Assets/readme/hero-light.svg" width="100%" alt="AV1 Player：Apple 芯片 Mac 上的 YouTube 下载、片库和播放器，没有 AV1 硬件解码器也能播 8K60 HDR。dav1d 在 CPU 上做熵解码、帧内预测和逆变换，Metal 在 GPU 上做帧间预测、去块滤波和 P010 打包，两边写进同一幅画面。">
</picture>

<br>

[![许可：BSD 2-Clause](https://img.shields.io/badge/license-BSD%202--Clause-788c5d?style=flat-square)](LICENSE)
![macOS 26+](https://img.shields.io/badge/macOS-26%2B-788c5d?style=flat-square)
![Swift · Metal](https://img.shields.io/badge/code-Swift%20%C2%B7%20Metal-788c5d?style=flat-square)
![AV1 最高 8K60 HDR](https://img.shields.io/badge/AV1-8K60%20HDR-d97757?style=flat-square)

[English](README.md) · **简体中文**

</div>

_最后更新：2026-12-26_

<img src="Assets/Icon.png" width="112" align="right" alt="AV1 Player 图标">

**AV1 Player**：一个 App 管完 YouTube 视频的下载、片库和播放。粘贴链接，视频会以最高画质（最高 8K HDR）直接存进片库；左右滑动选片，停一下就开始预览，回车播放。没有 AV1 硬件解码器的 Mac（M1、M2 系列）也能播 8K60：解码由 dav1d 和 Metal 分工完成。

## 构建

需要 Apple Silicon、macOS 26 或更新版本、Xcode 26 或对应的命令行工具。

```sh
brew install meson ninja yt-dlp ffmpeg
zsh build.sh
open ".build/AV1 Player.app"
```

meson 和 ninja 只在构建时使用。yt-dlp 和 ffmpeg 负责下载，没有它们仍可播放本地视频。首次构建会下载 [dav1d 1.5.4](https://code.videolan.org/videolan/dav1d/-/tree/1.5.4) 并校验 SHA-256。应用使用本地临时签名。没装完整的 Xcode 时，图标不会跟着浅色、深色模式变化。

## 使用

- **下载**：把链接粘贴到右上角，或直接拖进窗口。选中链接后，也可以用右键菜单“服务”里的“用 AV1 Player 下载”。退出后再打开会接着下。
  装有 YouTube8K 助手时，下载会使用它的 yt-dlp 和它读取的 Safari 登录状态；它的 Safari 服务也会把视频交给这个 App。
- **加入已有的视频**：点“+”，选文件或文件夹。“移入”会把文件搬进片库，“拷贝”保留原文件，在同一块 APFS 磁盘上几乎不占额外空间。支持 MP4、MOV 和 M4V。
- **删除**：文件会进废纸篓。

视频存放在 `~/Library/Application Support/AV1 Player/Library`，每部一个文件夹。

| 按键 | 片库 | 播放 |
| --- | --- | --- |
| ← → | 换片 | 后退、前进 10 秒 |
| 空格 | 播放 | 播放、暂停 |
| 回车 | 播放 | |
| ↑ ↓ | | 音量 |
| F、M、Z | | 全屏、静音、填满画面 |
| Esc | | 退出全屏或返回片库 |

## 解码流程

系统能解码的视频交给 AVPlayer。其余的 AV1 走下面的路径：

1. AVFoundation 拆出压缩数据。dav1d 用 CPU 做熵解码、帧内预测和逆变换。
2. 解析每一行时，[dav1d 补丁](Patches/dav1d-1.5.4.patch)记录平移类的帧间预测。参考帧一就绪，[Metal](Sources/Codec/predict.metal) 就把结果直接写进画面，dav1d 再叠加残差。
3. [环路去块滤波](Sources/Codec/deblock.metal)和 [P010 打包](Sources/Codec/pack.metal)也在 GPU 上完成。多帧的行合并在一次提交里，解码线程不用等它。
4. `AVSampleBufferRenderSynchronizer` 是唯一的时钟，声音和画面都跟着它。

GPU 预测和去块用于 8 位和 10 位 4:2:0，结果与 CPU 逐位相同。不支持 4:4:4 和 12 位。

看不见的工作一律不做。屏幕只能显示一半宽高时（例如在 4K 屏上看 8K），打包时就顺便缩小。窗口被挡住时停止解码，声音继续。片库背景播放的是从片子里截出的半分钟片段，最高 4K，HEVC 格式，所有 Mac 都能硬件解码；由 `ffmpeg` 在后台生成，每部最多占 95 MB。H.264 和 HEVC 的片子不用截，直接播放本身。进度条的缩略图用整部片的小副本，随下载附带，没有的也在后台生成。

16 GB 的 M1 Pro 播放一条 7680 × 4050、59.94 fps、HLG 的片子，按 4K 屏幕缩放：

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Assets/readme/power-dark.svg">
  <img src="Assets/readme/power-light.svg" width="100%" alt="同一条片子，1.3 版对 2.1 版。整机功耗 42.5 W 降到 30.4 W，CPU 6.0 核降到 2.9 核，内存 6.7 GB 降到 2.0 GB。">
</picture>

| | 1.3 版 | 2.1 版 |
| --- | --- | --- |
| 整机功耗（空闲时 11.6 W） | 42.5 W | 30.4 W |
| CPU | 6.0 核 | 2.9 核 |
| 内存 | 6.7 GB | 2.0 GB |
| 关闭影片后的内存 | | 0.1 GB |

测量时窗口是隐藏的，所以不含把画面显示到屏幕上的开销。8 位的 4K60 两个版本都在 22 W 左右：GPU 省下的 CPU 功耗和它自己用掉的差不多。

## 测试

```sh
zsh test.sh "/path/to/8k.mp4"
```

脚本先测试片库和下载：yt-dlp、Safari 登录、网络和废纸篓都换成替身，不会碰你自己的片库。然后逐帧比较 CPU、GPU 和混合解码的像素，再检查暂停、跳转、倍速和播完重播。测试静音，也不会显示窗口。

## 许可

[BSD 2-Clause](LICENSE)。另见 [dav1d 许可](Licenses/dav1d.txt)与 [Metal 滤镜](Sources/Codec/deblock.metal)文件头的版权声明，构建时会一并放入应用包。请只下载你有权保存的视频。
