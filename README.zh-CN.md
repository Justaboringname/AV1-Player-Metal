<img src="Assets/Icon.png" width="100" alt="AV1 Player 图标">

# AV1 Player

[English](README.md)

为 Apple Silicon Mac 开发的本地播放器，带有针对 M1 Pro 等机型的实验性 AV1 解码路径。双击应用先选片，在访达里对视频使用“打开方式”则直接播放。播放器只读原片，不转码，也不另存一份视频。

## 构建与运行

需要 Apple Silicon Mac、macOS 14 或更新版本，以及包含 Swift、Clang、Python 3 和 macOS SDK 的新版 Xcode 命令行工具。已有 Meson 和 Ninja 时可跳过第一条命令。

```sh
brew install meson ninja
zsh build.sh
open ".build/AV1 Player.app"
```

首次构建会下载 [dav1d 1.5.4](https://code.videolan.org/videolan/dav1d/-/tree/1.5.4)，校验 SHA-256，在构建目录内打补丁并静态链接。Metal 着色器在运行时编译。生成的应用使用本地临时签名，位于 `.build/`，可移到“应用程序”。

## 选片与播放

打开应用后，点击大封面或按回车播放最近打开的视频。其余影片在下方横向排列，滚动即可浏览。也可以把视频拖进窗口，或点“打开视频…”选择文件。若视频换过位置，按 ⌘O 重新选择即可。

播放器在本机偏好设置里保留最近 12 个文件的路径和显示信息，在应用缓存中保存缩小的 JPEG 封面。自定义解码路径从播放中的画面取帧，系统播放路径通过 AVFoundation 取帧。未取得封面时显示影片图标。右键点封面或打开“…”菜单，可以在访达中显示文件、移除单条记录或清除所有记录。移除记录会清理相应封面，原片保留。

| 快捷键 | 功能 |
| --- | --- |
| ⌘O | 选择本地视频 |
| ⌘1 | 停止并返回选片页 |
| Esc | 取消正在等待的文件读取 |
| ⌘R | 在访达中显示当前视频 |
| 空格、←、→ | 播放或暂停、后退 5 秒、前进 5 秒 |
| F | 进入或退出全屏 |
| ⇧F | 切换适应窗口与填满窗口。填满时会裁掉部分画面。 |

播放中静置两秒会隐藏控制栏，移动鼠标即可恢复。

## 解码流程

1. AVFoundation 读取本地 MP4、MOV 或 M4V。系统能解码和播放时优先使用 AVPlayer。自定义路径支持 8 位或 10 位 4:2:0 AV1，主要测试对象为带 AAC 音轨的 MP4。
2. 需要自定义解码时，AVAssetReader 把压缩数据交给 dav1d。CPU 负责熵解码、预测、逆变换和像素重建。CPU 和 GPU 通过 Metal 缓冲区共享图像。
3. [dav1d 补丁](Scripts/patch.py)把符合条件的超级块行交给 [Metal 内核](Sources/lf10.metal)，在画面成为参考帧之前，对亮度和色度做水平与垂直环路去块滤波。条件包括 10 位 4:2:0、128 像素超级块、宽度能被 128 整除，且未启用 AV1 超分辨率。播放队列偏短且 GPU 正忙时，CPU 会分担部分行。
4. 另一条 Metal 队列将 10 位像素打包为 P010，按片源标记 BT.2020、HLG 或 PQ。AVSampleBufferDisplayLayer 跟随音频播放器的时钟显示画面。

8K 播放仍会占用较多 CPU 和内存。以 7680 × 4050 为例，30 帧 P010 缓冲约占 2.8 GB 内存，另有解码器和显示缓冲。HDR 效果受屏幕影响。当前版本不处理 MKV、WebM、网络串流或外挂字幕。

## 复现验证

自备一条符合上面条件的 10 位 AV1 MP4。仓库不含测试视频。

```sh
zsh verify.sh "/path/to/video.mp4"
".build/AV1 Player.app/Contents/MacOS/AV1Player" --playback-check --file "/path/to/video.mp4" --full --regular-window
```

第一条命令最多比较 360 帧，逐帧检查纯 CPU、Metal 去块和混合去块三种路径的时间戳与 P010 有效像素的 SHA-256 摘要。任一 GPU 路径没有实际处理视频行时，校验会报错。第二条命令静音测试普通窗口播放。自定义解码路径下，去掉 `--full` 可用长于 46 秒的片源测试暂停、恢复和跳转至第 41 秒。系统 AVPlayer 路径只做短时检查。

在一台 M1 Pro 上，1.2 版播放引擎用 960 × 506 点的普通窗口播放了完整的 209.746 秒样片。片源为 7680 × 4050、59.94 fps、HLG。播放器提交 12,569 帧，主动跳帧 0 次，重新缓冲 0 次，系统渲染器报告丢帧 10 帧（约 0.08%）。新增选片页的 1.3 版通过了 360 帧对照和短时播放测试。其他片源、全屏或不同负载下的结果可能不同。

## 许可

项目使用 [BSD 2-Clause](LICENSE)。另见 [dav1d 许可](Licenses/dav1d.txt)与 [Metal 滤镜](Sources/lf10.metal)文件头的版权声明。构建时会一并放入应用包。
