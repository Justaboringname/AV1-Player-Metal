import AVKit
import AppKit
import UniformTypeIdentifiers
import VideoToolbox

@main
final class Viewer: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private static let trial = CommandLine.arguments.contains("--playback-check")
  private static let fullScreenCheck = trial && CommandLine.arguments.contains("--check-fullscreen")
  private var window: NSWindow!
  private var playbackBar: PlaybackBar?
  private var player: AVPlayer? { film?.player ?? video.player }
  private func stopPlayback() {
    observer = nil
    playbackBar?.removeFromSuperview()
    playbackBar = nil
    video.player?.pause()
    video.player = nil
    film?.stop()
    film = nil
    controlsHidden = false
    wasPlaying = false
    dragging = false
    video.controlsStyle = .floating
    video.showsFullScreenToggleButton = true
    video.isHidden = true
  }
  private func switchFullScreen() {
    userActivity()
    window.toggleFullScreen(nil)
  }
  private var video: AVPlayerView!
  private var requested: URL?
  private var loading: Task<Void, Never>?
  private func cancelOpen() {
    loading?.cancel()
    loading = nil
    library?.isLoading = false
  }
  private var command: NSMenuItem!
  private var current: URL?
  private var film: Movie?
  private var fillMode = false
  private var keyMonitor: Any?
  private var poll: Timer?
  private var controlTimer: Timer?
  private var mouseMonitor: Any?
  private var idleSince = 0.0
  private var wasPlaying = false
  private var controlsHidden = false
  private var dragging = false
  private var lastMouse = NSPoint.zero
  private func visibility(_ visible: Bool) {
    guard controlsHidden == visible else { return }
    controlsHidden = !visible
    if let playbackBar {
      playbackBar.isHidden = !visible
    } else {
      video.controlsStyle = visible ? .floating : .none
      if visible { video.showsFullScreenToggleButton = true }
    }
    if !visible, let w = video.window, w.isKeyWindow, w.styleMask.contains(.fullScreen),
      w.frame.contains(NSEvent.mouseLocation)
    {
      NSCursor.setHiddenUntilMouseMoves(true)
    }
  }
  private func userActivity() {
    idleSince = CACurrentMediaTime()
    visibility(true)
  }
  private func updateControls() {
    guard let p = player else { return }
    let playing = p.rate > 0 || (film?.continuingPlayback ?? false)
    playbackBar?.refresh(playing: playing)
    if !playing || playing != wasPlaying || dragging || playbackBar?.interacting == true {
      userActivity()
    } else if CACurrentMediaTime() - idleSince >= 2.0 {
      visibility(false)
    }
    wasPlaying = playing
  }
  private func installControls() {
    window.acceptsMouseMovedEvents = true
    lastMouse = NSEvent.mouseLocation
    mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [
      .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .scrollWheel,
    ]) { [weak self] e in
      guard let self = self else { return e }
      if e.type == .leftMouseUp { self.dragging = false }
      guard e.window == self.video.window || e.window == self.window else { return e }
      if e.type == .leftMouseDown || e.type == .leftMouseDragged { self.dragging = true }
      if e.type == .leftMouseDown && e.clickCount == 2,
        let bar = self.playbackBar, e.window === self.window,
        !bar.frame.contains(self.container.convert(e.locationInWindow, from: nil))
      {
        self.switchFullScreen()
        return nil
      }
      let loc = NSEvent.mouseLocation
      if e.type != .mouseMoved || loc != self.lastMouse { self.userActivity() }
      self.lastMouse = loc
      return e
    }
    let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      guard let self = self else { return }
      if NSEvent.pressedMouseButtons & 1 == 0 { self.dragging = false }
      if let w = self.video.window {
        if !w.acceptsMouseMovedEvents { w.acceptsMouseMovedEvents = true }
        let loc = NSEvent.mouseLocation
        if self.lastMouse != loc && w.frame.contains(loc) && !Self.trial { self.userActivity() }
        self.lastMouse = loc
      }
      self.updateControls()
    }
    controlTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  private var library: LibraryView?
  private var container: NSView!
  private var observer: NSKeyValueObservation?
  static func main() {
    let app = NSApplication.shared
    let viewer = Viewer()
    app.setActivationPolicy(trial && !fullScreenCheck ? .accessory : .regular)
    app.delegate = viewer
    withExtendedLifetime(viewer) { app.run() }
  }
  func applicationWillFinishLaunching(_ notification: Notification) {
    set_gpu_mode(1)
    VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_AV1)
  }
  func application(_ sender: NSApplication, openFile filename: String) -> Bool {
    let url = URL(fileURLWithPath: filename)
    if window != nil { open(url) } else { requested = url }
    return true
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let bar = NSMenu()
    func menu(_ title: String) -> NSMenu {
      let mi = bar.addItem(withTitle: title, action: nil, keyEquivalent: "")
      let m = NSMenu(title: title)
      mi.submenu = m
      return m
    }
    let root = menu("AV1 Player")
    root.addItem(
      withTitle: "退出播放器", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let file = menu("文件")
    file.addItem(withTitle: "打开视频…", action: #selector(choose), keyEquivalent: "o").target = self
    file.addItem(withTitle: "返回选片窗口", action: #selector(showLibrary), keyEquivalent: "1").target =
      self
    file.addItem(withTitle: "在访达中显示", action: #selector(reveal), keyEquivalent: "r").target = self
    file.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let display = menu("显示")
    let fs = display.addItem(
      withTitle: "切换全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    fs.keyEquivalentModifierMask = [.control, .command]
    command = display.addItem(withTitle: "填充屏幕", action: #selector(fill), keyEquivalent: "F")
    command.keyEquivalentModifierMask = [.shift]
    command.target = self
    NSApp.mainMenu = bar
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 960, height: 506),
      styleMask: [.resizable, .closable, .titled, .miniaturizable], backing: .buffered, defer: false
    )
    window.delegate = self
    window.isReleasedWhenClosed = false
    window.backgroundColor = .black
    window.collectionBehavior = [.fullScreenPrimary]
    video = AVPlayerView(frame: window.contentView!.bounds)
    video.controlsStyle = .floating
    video.showsFullScreenToggleButton = true
    video.videoGravity = .resizeAspect
    container = NSView(frame: window.contentView!.bounds)
    video.autoresizingMask = [.width, .height]
    window.contentView = container
    container.addSubview(video)
    window.title = "AV1 Player"
    window.minSize = NSSize(width: 540, height: 370)
    window.center()
    if Self.trial && !Self.fullScreenCheck {
      if !CommandLine.arguments.contains("--regular-window") {
        window.setFrame(NSRect(x: 20, y: 90, width: 480, height: 280), display: true)
      }
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      window.ignoresMouseEvents = true
      window.level = .floating
      window.orderFrontRegardless()
    } else {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }
    installControls()
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      guard let self = self, e.window == self.window || e.window?.firstResponder is AVPlayerView
      else { return e }
      if e.keyCode == 53 && self.loading != nil && self.window.attachedSheet == nil {
        self.cancelOpen()
        return nil
      }
      if let library = self.library {
        if (e.keyCode == 36 || e.keyCode == 76)
          && e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
          && self.window.attachedSheet == nil
        {
          if !e.isARepeat && !library.isLoading { library.startFirst() }
          return nil
        }
        return e
      }
      self.userActivity()
      if e.keyCode == 3
        && e.modifierFlags.intersection([.command, .shift, .option, .control]) == .shift
      {
        if !e.isARepeat { self.fill() }
        return nil
      }
      if e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
        let p = self.player
      {
        if e.keyCode == 49 {
          if !e.isARepeat {
            if p.rate == 0 {
              if p.currentTime().seconds >= (p.currentItem?.duration.seconds ?? 0) - 0.1 {
                p.seek(to: .zero)
              }
              p.play()
            } else {
              p.pause()
            }
          }
          return nil
        }
        if e.keyCode == 123 || e.keyCode == 124 {
          let dest = max(
            0,
            min(
              (p.currentItem?.duration.seconds ?? 0) - 0.08,
              p.currentTime().seconds + (e.keyCode == 123 ? -5 : 5)))
          p.seek(
            to: CMTime(seconds: dest, preferredTimescale: 60000), toleranceBefore: .zero,
            toleranceAfter: .zero)
          return nil
        }
        if e.keyCode == 3 {
          if !e.isARepeat { self.switchFullScreen() }
          return nil
        }
      }
      return e
    }
    if let url = requested {
      open(url)
    } else if Self.trial {
      guard let index = CommandLine.arguments.firstIndex(of: "--file"),
        index + 1 < CommandLine.arguments.count
      else { exit(3) }
      open(URL(fileURLWithPath: CommandLine.arguments[index + 1]))
    } else {
      showLibrary()
    }
  }
  @objc func showLibrary() {
    cancelOpen()
    guard library == nil else { return }
    userActivity()
    stopPlayback()
    current = nil
    window.representedURL = nil
    window.title = "AV1 Player"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask.insert(.fullSizeContentView)
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = .black
    window.contentMinSize = NSSize(width: 520, height: 295)
    let home = LibraryView(frame: container.bounds)
    home.play = { [weak self] url in self?.open(url) }
    home.browse = { [weak self] in self?.choose() }
    home.resized = { [weak self, weak home] in
      guard let self, let home, !self.window.styleMask.contains(.fullScreen) else { return }
      self.window.setContentSize(home.preferredSize)
      self.window.center()
    }
    video.isHidden = true
    container.addSubview(home)
    library = home
    home.resized?()
  }
  private func presentPlayer() {
    guard library != nil else { return }
    library?.removeFromSuperview()
    library = nil
    window.styleMask.remove(.fullSizeContentView)
    window.minSize = NSSize(width: 540, height: 370)
    window.titleVisibility = .visible
    window.titlebarAppearsTransparent = false
    window.appearance = nil
    window.backgroundColor = .black
    if !window.styleMask.contains(.fullScreen) {
      window.setContentSize(NSSize(width: 960, height: 506))
      window.center()
    }
  }
  @objc func reveal() { if let f = current { NSWorkspace.shared.activateFileViewerSelecting([f]) } }
  func warn(_ text: String) {
    if Self.trial {
      print("error", text)
      exit(3)
    }
    let alert = NSAlert()
    alert.messageText = "无法播放"
    alert.informativeText = text
    alert.beginSheetModal(for: window)
  }
  func open(_ url: URL) {
    guard url.isFileURL else { return }
    if current == nil && !Self.trial { showLibrary() }
    cancelOpen()
    library?.isLoading = true
    loading = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if !Task.isCancelled {
          self.loading = nil
          self.library?.isLoading = false
        }
      }
      let asset = AVURLAsset(url: url)
      do {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
          if !Task.isCancelled { self.warn("没有找到视频轨道。请打开本地视频。") }
          return
        }
        let (formats, decodable, size, fps) = try await track.load(
          .formatDescriptions, .isDecodable, .naturalSize, .nominalFrameRate)
        let (playable, duration) = try await asset.load(.isPlayable, .duration)
        let av1 = formats.contains {
          CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_AV1
        }
        if av1 && (!decodable || !playable),
          let audio = try await asset.loadTracks(withMediaType: .audio).first
        {
          _ = try await audio.load(.timeRange)
        }
        guard !Task.isCancelled else { return }
        let bytes = await Task.detached {
          (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }.value
        guard !Task.isCancelled else { return }
        if self.start(
          asset, track, useDecoder: av1 && (!decodable || !playable), playable: playable),
          !Self.trial
        {
          RecentVideos.remember(url, size: size, fps: fps, seconds: duration.seconds, bytes: bytes)
          if !Preview.exists(url) {
            let time = duration.seconds.isFinite ? max(0, min(3, duration.seconds * 0.1)) : 0
            if let movie = self.film {
              movie.capturePreview = { pts, frame in
                guard pts >= time else { return false }
                Preview.cache(CIImage(cvPixelBuffer: frame), for: url)
                return true
              }
            } else {
              Preview.generate(for: asset, seconds: time)
            }
          }
        }
      } catch {
        if !Task.isCancelled {
          self.warn("请检查文件是否可用，或按 ⌘O 重新选择。\n" + error.localizedDescription)
        }
      }
    }
  }
  private func start(_ a: AVURLAsset, _ t: AVAssetTrack, useDecoder: Bool, playable: Bool) -> Bool {
    let url = a.url
    guard useDecoder || playable else {
      warn("系统不能识别这个视频。")
      return false
    }
    userActivity()
    stopPlayback()
    let p: AVPlayer
    if useDecoder {
      do {
        let m = try Movie(asset: a, track: t, view: container)
        m.failed = { [weak self] text in self?.warn(text) }
        film = m
        p = m.player
      } catch {
        warn(error.localizedDescription)
        return false
      }
    } else {
      p = AVPlayer(playerItem: AVPlayerItem(asset: a))
    }
    presentPlayer()
    current = url
    p.isMuted = Self.trial
    if let film {
      // Never attach the audio-only composition to AVPlayerView. Its private
      // full-screen controller can only transfer the audio placeholder.
      film.surface.frame = container.bounds
      film.surface.layoutSubtreeIfNeeded()
      let bar = PlaybackBar(player: p, seconds: a.duration.seconds, in: container)
      bar.toggleWindow = { [weak self] in self?.switchFullScreen() }
      playbackBar = bar
    } else {
      video.isHidden = false
      video.player = p
    }
    window.title = url.deletingPathExtension().lastPathComponent
    window.representedURL = url
    updateGravity()
    if film == nil {
      observer = p.currentItem?.observe(\.status, options: [.new]) { [weak self] item, _ in
        if item.status == .failed {
          DispatchQueue.main.async { self?.warn(item.error?.localizedDescription ?? "无法打开文件。") }
        }
      }
      p.play()
    }
    if Self.trial {
      let start = Date()
      var jumped = false
      var tick = 0
      var enteredAt = 0
      var hiddenAt = 0
      var returnedAt = 0
      poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in
        tick += 1
        let time = p.currentTime().seconds
        guard let m = film else {
          print(time, video.isReadyForDisplay)
          if time > 5 { exit(0) }
          if tick > 15 { exit(3) }
          return
        }
        print(
          "tick", tick, time, p.rate, m.lastPTS, m.submitted, m.dropped, m.refills, m.jumps,
          m.surface.bounds, m.surface.screen.status.rawValue, m.surface.isHiddenOrHasHiddenAncestor,
          metal_rows(), controlsHidden ? "hidden" : "visible", m.surface.window != nil)
        if tick == 2 || tick == 6 { print(m.info) }
        fflush(stdout)
        if Self.fullScreenCheck {
          guard let bar = playbackBar, m.surface.superview === container,
            m.surface.window === window, !m.surface.isHiddenOrHasHiddenAncestor,
            video.isHidden, video.player == nil, bar.superview === container
          else {
            print("Unstable presentation hierarchy")
            exit(10)
          }
          let full = window.styleMask.contains(.fullScreen)
          if tick > 55 {
            print("Fullscreen check timed out")
            exit(11)
          }
          if enteredAt == 0 && time > 1 {
            enteredAt = tick
            bar.pressFullScreen()
          } else if enteredAt > 0 && full && tick >= enteredAt + 3 {
            let fitted =
              m.surface.bounds.size == container.bounds.size
              && m.surface.screen.frame == m.surface.bounds
            print(
              "Fullscreen", full, "fitted", fitted, "bar hidden", bar.isHidden, "status",
              m.surface.screen.status.rawValue)
            if hiddenAt == 0 && fitted && bar.isHidden && time > 3
              && m.surface.screen.status == .rendering
            {
              hiddenAt = tick
              bar.seek(to: 26)
            } else if hiddenAt > 0 && returnedAt == 0 && time >= 26.3 && m.lastPTS >= 26.3 {
              guard fitted && m.surface.screen.status == .rendering else { exit(12) }
              userActivity()
              p.pause()
              guard !bar.isHidden else { exit(13) }
              returnedAt = tick
            } else if returnedAt > 0 && tick == returnedAt + 9 {
              bar.pressFullScreen()
              p.play()
            }
          } else if returnedAt > 0 && !full && tick >= returnedAt + 11 && time > 27 {
            print("PASS fullscreen, hide, seek, pause, show and restore", time, m.submitted)
            p.pause()
            exit(0)
          }
          return
        }
        if CommandLine.arguments.contains("--full") {
          if #available(macOS 14.4, *), tick % 10 == 0 || time >= a.duration.seconds - 0.005 {
            m.surface.screen.sampleBufferRenderer.loadVideoPerformanceMetrics { metrics in
              if let x = metrics {
                print(
                  "METRICS", x.totalNumberOfFrames, x.numberOfDroppedFrames,
                  x.numberOfCorruptedFrames, x.totalAccumulatedFrameDelay)
                fflush(stdout)
              }
            }
          }
          if time >= a.duration.seconds - 0.005 && m.lastPTS > a.duration.seconds - 0.25 {
            print("COMPLETE", time, m.submitted, m.dropped, m.refills)
            p.pause()
            poll?.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
            return
          }
          if Double(tick) > max(330, a.duration.seconds * 2 + 30) { exit(9) }
          return
        }
        if tick == 4 {
          userActivity()
          fill()
        }
        if tick == 6 { fill() }
        if tick == 8 { p.pause() }
        if tick == 9 { p.play() }
        if !jumped && tick == 11 {
          jumped = true
          p.seek(
            to: CMTime(seconds: 41, preferredTimescale: 60000), toleranceBefore: .zero,
            toleranceAfter: .zero)
        }
        if time > 45 && m.lastPTS > 45 && abs(time - m.lastPTS) < 0.25 {
          print("PASS", Date().timeIntervalSince(start))
          p.pause()
          exit(0)
        }
        if tick > 35 { exit(5) }
      }
    }
    return true
  }
  func updateGravity() {
    let gravity: AVLayerVideoGravity = fillMode ? .resizeAspectFill : .resizeAspect
    video.videoGravity = gravity
    film?.surface.screen.videoGravity = gravity
    command.state = fillMode ? .on : .off
  }
  func windowWillClose(_ notification: Notification) {
    cancelOpen()
    controlTimer?.invalidate()
    if let t = mouseMonitor { NSEvent.removeMonitor(t) }
    if let t = keyMonitor { NSEvent.removeMonitor(t) }
    stopPlayback()
  }
  @objc func choose() {
    guard window.attachedSheet == nil else { return }
    let d = NSOpenPanel()
    d.allowsMultipleSelection = false
    d.allowedContentTypes = [
      .mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .movie,
    ]
    d.canChooseDirectories = false
    d.canChooseFiles = true
    d.directoryURL = RecentVideos.files.first?.deletingLastPathComponent()
    d.beginSheetModal(for: window) { [weak self] response in
      if response == .OK, let u = d.url { self?.open(u) }
    }
  }
  @objc func fill() {
    fillMode.toggle()
    updateGravity()
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
