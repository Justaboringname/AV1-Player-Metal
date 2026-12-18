import AVFoundation
import AppKit
import VideoToolbox

// Single serial decoder. Cancel pending reads when the player jumps or a new item replaces it.
private let decoding = DispatchQueue(label: "local.av1.render", qos: .userInitiated)
private enum MovieError: Error { case decoder, pixel, input }
private final class Job {
  private let lock = NSCondition()
  private var done = false
  var stopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return done
  }
  func cancel() {
    lock.lock()
    done = true
    lock.broadcast()
    lock.unlock()
  }
  private var remaining = 30
  func releaseSlot() {
    lock.lock()
    remaining += 1
    lock.signal()
    lock.unlock()
  }
  func take() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    while !done && remaining == 0 { lock.wait() }
    if done { return false }
    remaining -= 1
    return true
  }
}
final class Surface: NSView {
  let screen = AVSampleBufferDisplayLayer()
  override init(frame rect: NSRect) {
    super.init(frame: rect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
    layer?.addSublayer(screen)
    screen.videoGravity = .resizeAspect
    autoresizingMask = [.width, .height]
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    screen.frame = bounds
    CATransaction.commit()
  }
}
final class Movie {
  let player: AVPlayer
  let item: AVPlayerItem
  let asset: AVURLAsset
  let track: AVAssetTrack
  let surface: Surface
  private var job: Job?
  private var queue: [CMSampleBuffer] = []
  private var ticker: Timer?
  private var jumpToken: NSObjectProtocol?
  private var autoStart = true
  var continuingPlayback: Bool { preroll && autoStart && submitted > 0 }
  private var ended = false
  private var seekWork: DispatchWorkItem?
  private var busy = false
  private var requestedTime = 0.0, preroll = true
  private var lastClock = 0.0
  private var lastWall = CACurrentMediaTime()
  private var resumed = 0.0
  private var startAfter: Double?
  private var balancing = false
  private func didSeek(_ now: Double) -> Bool {
    let wall = CACurrentMediaTime()
    let elapsed = max(0, wall - lastWall)
    let tolerance = (preroll || wall - resumed < 0.55) ? 0.48 : 0.115
    return now < lastClock - tolerance || now > lastClock + elapsed + tolerance
  }
  private var activity: NSObjectProtocol?
  private func active(_ yes: Bool) {
    if yes && activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "AV1 视频播放")
    } else if !yes, let a = activity {
      ProcessInfo.processInfo.endActivity(a)
      activity = nil
    }
  }
  private var waitingForJump = false
  var failed: ((String) -> Void)?
  var capturePreview: ((Double, CVPixelBuffer) -> Bool)?
  var lastPTS = 0.0, submitted = 0, dropped = 0, refills = 0, jumps = 0, firstPTS = Double.nan
  var info = ""
  init(asset: AVURLAsset, track: AVAssetTrack, view: NSView) throws {
    self.asset = asset
    self.track = track
    let c = AVMutableComposition()
    let duration = asset.duration
    if let a = asset.tracks(withMediaType: .audio).first,
      let t = c.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    {
      try t.insertTimeRange(a.timeRange, of: a, at: a.timeRange.start)
    }
    if c.duration < duration {
      c.insertEmptyTimeRange(CMTimeRange(start: c.duration, end: duration))
    }
    item = AVPlayerItem(asset: c)
    player = AVPlayer(playerItem: item)
    player.automaticallyWaitsToMinimizeStalling = false
    surface = Surface(frame: view.bounds)
    view.addSubview(surface)
    jumpToken = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemTimeJumped, object: item, queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      let now = self.player.currentTime().seconds
      guard now.isFinite else { return }
      if !self.didSeek(now) { return }
      self.jumps += 1
      self.reset(to: max(0, now), wait: true)
    }
    let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
    ticker = timer
    RunLoop.main.add(timer, forMode: .common)
    reset(to: 0, wait: false)
  }
  func stop() {
    active(false)
    ticker?.invalidate()
    ticker = nil
    if let t = jumpToken {
      NotificationCenter.default.removeObserver(t)
      jumpToken = nil
    }
    seekWork?.cancel()
    job?.cancel()
    job = nil
    player.pause()
    queue.removeAll()
    surface.screen.flushAndRemoveImage()
    surface.removeFromSuperview()
  }
  deinit { stop() }
  private func reset(to time: Double, wait: Bool) {
    if player.rate > 0 {
      autoStart = true
      player.pause()
    }
    startAfter = nil
    requestedTime = time
    lastPTS = time
    lastClock = time
    lastWall = CACurrentMediaTime()
    preroll = true
    active(true)
    waitingForJump = true
    job?.cancel()
    seekWork?.cancel()
    surface.screen.flush()
    queue.removeAll()
    let j = Job()
    job = j
    ended = false
    busy = false
    let source = asset
    let video = track
    let work = DispatchWorkItem { [weak self] in
      guard !j.stopped else { return }
      self?.waitingForJump = false
      decoding.async { [weak self] in
        do {
          try Movie.decode(source, video, time, j) { [weak self] frame in
            DispatchQueue.main.async { [weak self] in
              guard let self = self, !j.stopped else { return }
              self.queue.append(frame)
            }
          }
          DispatchQueue.main.async { [weak self] in if !j.stopped { self?.ended = true } }
        } catch {
          DispatchQueue.main.async { [weak self] in if !j.stopped { self?.abort("无法解码这条 AV1 视频。") }
          }
        }
      }
    }
    seekWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (wait ? 0.10 : 0), execute: work)
  }
  private func abort(_ reason: String) {
    guard !busy else { return }
    busy = true
    stop()
    failed?(reason)
  }
  private func tick() {
    guard !busy, !waitingForJump else { return }
    if item.status == .failed {
      abort(item.error?.localizedDescription ?? "音轨加载失败")
      return
    }
    guard item.status == .readyToPlay, let tb = item.timebase else { return }
    let screen = surface.screen
    if screen.controlTimebase !== tb { screen.controlTimebase = tb }
    if screen.status == .failed {
      abort(screen.error?.localizedDescription ?? "无法显示视频")
      return
    }
    let now = player.currentTime().seconds
    guard now.isFinite else { return }
    if didSeek(now) {
      jumps += 1
      reset(to: max(0, now), wait: true)
      return
    }
    lastClock = now
    lastWall = CACurrentMediaTime()
    if !balancing && lastPTS < now + 0.027 && queue.count < 4 && !preroll {
      balancing = true
      set_gpu_mode(2)
    } else if balancing && queue.count >= 22 && !preroll {
      balancing = false
      set_gpu_mode(1)
    }
    if preroll {
      if player.rate > 0 {
        autoStart = true
        player.pause()
      }
      // Never count stale samples against the forward buffer.
      while queue.count > 1 && queue[1].presentationTimeStamp.seconds <= now {
        queue.removeFirst()
        job?.releaseSlot()
        dropped += 1
      }
      if startAfter == nil && !ended && queue.count < 28 { return }
    }
    active(player.rate > 0 || (preroll && autoStart))
    while let f = queue.first, screen.isReadyForMoreMediaData {
      let pts = f.presentationTimeStamp.seconds
      if pts > now + 0.085 { break }
      queue.removeFirst()
      job?.releaseSlot()
      if pts < now - 0.016 && player.rate > 0
        && (queue.first?.presentationTimeStamp.seconds ?? .infinity) <= now
      {
        dropped += 1
        continue
      }
      if submitted == 0, let buf = f.imageBuffer {
        info =
          "\(CVPixelBufferGetPixelFormatType(buf)) \(CVPixelBufferGetWidth(buf))x\(CVPixelBufferGetHeight(buf)) \(CVBufferCopyAttachments(buf,.shouldPropagate) as Any)"
        firstPTS = pts
      }
      if let capturePreview, let buf = f.imageBuffer, capturePreview(pts, buf) {
        self.capturePreview = nil
      }
      screen.enqueue(f)
      lastPTS = pts
      submitted += 1
    }
    if preroll {
      if !autoStart {
        preroll = false
        return
      }
      if startAfter == nil {
        startAfter = lastWall + (requestedTime == 0 && refills == 0 ? 0.35 : 0.045)
      }
      if lastWall >= startAfter! {
        startAfter = nil
        preroll = false
        resumed = lastWall
        autoStart = false
        player.playImmediately(atRate: player.defaultRate)
      }
      return
    }
    if !ended && submitted > 0 && player.rate > 0 && now - lastPTS > 0.11 && queue.isEmpty {
      autoStart = true
      preroll = true
      refills += 1
      player.pause()
    }
  }
  private static func decode(
    _ a: AVURLAsset, _ t: AVAssetTrack, _ pos: Double, _ j: Job, deliver: (CMSampleBuffer) -> Void
  ) throws {
    guard let d = decoder_open(8, 18) else { throw MovieError.decoder }
    defer { decoder_free(d) }
    let reader = try AVAssetReader(asset: a)
    let out = AVAssetReaderTrackOutput(track: t, outputSettings: nil)
    out.alwaysCopiesSampleData = false
    reader.add(out)
    let target = CMTime(seconds: pos, preferredTimescale: 60000)
    reader.timeRange = CMTimeRange(start: target, end: a.duration)
    guard reader.startReading() else { throw MovieError.input }
    defer { reader.cancelReading() }
    var stamp: Int64 = 0
    var awaiting: CMSampleBuffer?
    func publish() throws {
      guard let ready = awaiting else { return }
      guard complete_pixels(d) != 0 else { throw MovieError.pixel }
      deliver(ready)
      awaiting = nil
    }
    let duration = CMTime(
      seconds: 1.0 / max(Double(t.nominalFrameRate), 1.0), preferredTimescale: 60000)
    while !j.stopped {
      let reading = try autoreleasepool { () throws -> Bool in
        guard let b = out.copyNextSampleBuffer() else { return false }
        if let block = b.dataBuffer, b.totalSampleSize > 0 {
          let p = b.presentationTimeStamp.convertScale(60000, method: .default).value
          if feed(d, block, p) != 0 { throw MovieError.input }
        }
        return true
      }
      if !reading { finish_input(d) }
      while !j.stopped {
        let result = receive(d, &stamp)
        if result == 0 { break }
        if result < 0 { throw MovieError.decoder }
        if stamp < target.value - duration.value + 1 { continue }
        try publish()
        if !j.take() { return }
        try autoreleasepool {
          guard let img = frame(d) else { throw MovieError.pixel }
          var fmt: CMVideoFormatDescription?
          guard
            CMVideoFormatDescriptionCreateForImageBuffer(
              allocator: nil, imageBuffer: img, formatDescriptionOut: &fmt) == 0, let fmt = fmt
          else { throw MovieError.pixel }
          var ti = CMSampleTimingInfo(
            duration: duration, presentationTimeStamp: CMTime(value: stamp, timescale: 60000),
            decodeTimeStamp: .invalid)
          var sample: CMSampleBuffer?
          guard
            CMSampleBufferCreateReadyWithImageBuffer(
              allocator: nil, imageBuffer: img, formatDescription: fmt, sampleTiming: &ti,
              sampleBufferOut: &sample) == 0, let sample = sample
          else { throw MovieError.pixel }
          awaiting = sample
        }
      }
      if !reading {
        try publish()
        if reader.status == .failed { throw MovieError.input }
        break
      }
    }
  }
}
