import AVFoundation
import AppKit

/// AV1 on Macs without a hardware decoder. A render synchronizer is the only clock; it follows
/// the audio device, or the host clock for silent files.
@MainActor
final class SoftwareEngine: PlaybackEngine {
  var view: NSView { surface }
  let duration: Double
  private(set) var wantsPlay = false
  private(set) var isBuffering = true
  private(set) var hasEnded = false
  var onChange: (() -> Void)?
  var onFailure: ((String) -> Void)?

  private let surface: VideoSurface
  private let source: MediaSource
  private let layer = AVSampleBufferDisplayLayer()
  private let clock = AVSampleBufferRenderSynchronizer()
  private var video: VideoFeeder!
  private var audio: AudioFeeder?
  private let wake = WakeLock()
  private var generation = 0
  private var position = 0.0  // while the clock is not valid for the current request
  private var clockValid = false
  private var videoReady = false
  private var audioReady = false
  private var rebuffers = 0
  private var halfSize = false
  private var resting = false  // nobody can see the picture: only sound goes on
  private var restTask: Task<Void, Never>?
  private var redrawTask: Task<Void, Never>?
  static var restDelay = 10.0  // long enough for a look at another window
  private var endObserver: Any?
  private var observers: [NSObjectProtocol] = []

  init(source: MediaSource) {
    self.source = source
    duration = source.duration
    surface = VideoSurface(layer, transform: source.video.transform)
    clock.delaysRateChangeUntilHasSufficientMediaData = false
    let renderer = layer.sampleBufferRenderer
    clock.addRenderer(renderer)
    video = VideoFeeder(source: source, renderer: renderer, timebase: clock.timebase) {
      [weak self] generation, event in
      DispatchQueue.main.async { self?.handle(event, generation) }
    }
    surface.onResize = { [weak self] in self?.chooseSize() }
    surface.onVisibility = { [weak self] in self?.visibilityChanged($0) }
    chooseSize()
    if source.hasAudio {
      let audio = AudioFeeder(source: source) { [weak self] generation in
        DispatchQueue.main.async {
          guard let self, generation == self.generation else { return }
          self.audioReady = true
          self.runClock()
        }
      }
      clock.addRenderer(audio.renderer)
      self.audio = audio
      // The system empties the audio queue when the output device changes.
      for name in [
        Notification.Name.AVSampleBufferAudioRendererWasFlushedAutomatically,
        .AVSampleBufferAudioRendererOutputConfigurationDidChange,
      ] {
        observers.append(
          NotificationCenter.default.addObserver(forName: name, object: audio.renderer, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.restartAudio() }
          })
      }
    }
    if duration.isFinite && duration > 0 {
      endObserver = clock.addBoundaryTimeObserver(
        forTimes: [NSValue(time: CMTime(seconds: duration, preferredTimescale: 1_000_000))], queue: .main
      ) { [weak self] in MainActor.assumeIsolated { self?.reachedEnd() } }
    }
  }

  func stop() {
    generation += 1
    clock.rate = 0
    video.close()
    audio?.stop()
    layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    if let endObserver { clock.removeTimeObserver(endObserver) }
    endObserver = nil
    observers.forEach(NotificationCenter.default.removeObserver)
    observers = []
    restTask?.cancel()
    redrawTask?.cancel()
    wake.hold(false)
    onChange = nil
    onFailure = nil
    view.removeFromSuperview()
  }

  // MARK: What the user wants

  var currentTime: Double {
    if hasEnded { return duration }
    return clockValid ? min(max(0, clock.currentTime().seconds), duration) : position
  }
  var rate: Float = 1 {
    didSet {
      if clock.rate > 0 { clock.rate = rate }
      video.clockChanged(clockValid ? generation : -1)
      onChange?()
    }
  }
  var volume: Float {
    get { audio?.renderer.volume ?? 1 }
    set {
      audio?.renderer.volume = newValue
      onChange?()
    }
  }
  var isMuted: Bool {
    get { audio?.renderer.isMuted ?? false }
    set {
      audio?.renderer.isMuted = newValue
      onChange?()
    }
  }
  var gravity: AVLayerVideoGravity {
    get { layer.videoGravity }
    set {
      layer.videoGravity = newValue
      chooseSize()
    }
  }

  /// An 8K picture takes 93 MB, and a 4K screen shows a quarter of it. Where half the width and
  /// height is enough, the decoder scales the picture instead of the window server.
  private func chooseSize() {
    let video = source.video, pixels = surface.pixelSize
    let shape = video.attachments[kCVImageBufferPixelAspectRatioKey as String] as? [String: Double]
    let stretch = shape.map {
      ($0[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String] ?? 1)
        / max($0[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String] ?? 1, 1e-6)
    }
    let shown = CGSize(width: video.size.width * (stretch ?? 1), height: video.size.height)
    guard shown.width > 0, shown.height > 0 else { return }
    let across = pixels.width / shown.width, down = pixels.height / shown.height
    let scale = layer.videoGravity == .resizeAspectFill ? max(across, down) : min(across, down)
    let half = shown.width * scale <= video.size.width / 2 + 1 && scale <= 0.5 + 1 / video.size.height
    guard half != halfSize else { return }
    halfSize = half
    self.video.setHalfSize(half)
    // Playback changes over within the frames already queued. A still picture has to be decoded
    // again. Wait a moment, because Play often follows and would have to wait for that.
    redrawTask?.cancel()
    guard !half else { return }
    redrawTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard let self, !Task.isCancelled, clockValid, clock.rate == 0, !hasEnded else { return }
      begin(at: currentTime)
    }
  }
  var statistics: PlaybackStatistics {
    var result = video.statistics
    result.rebuffers = rebuffers
    return result
  }

  var keepsAwake = true
  func play() {
    wantsPlay = true
    wake.hold(keepsAwake)
    if hasEnded || generation == 0 { begin(at: hasEnded ? 0 : position) } else { runClock() }
    onChange?()
  }
  func pause() {
    wantsPlay = false
    wake.hold(false)
    clock.rate = 0
    if clockValid { video.clockChanged(generation) }
    onChange?()
  }
  func seek(to time: Double, _ mode: SeekMode) {
    let target = min(max(0, time), max(0, duration - 0.05))
    begin(at: landing(for: target, mode))
    onChange?()
  }

  /// Seconds of film decoded per second, as measured on an M1 Pro. The GPU helps most at 8K.
  private var decodingSpeed: Double {
    let pixels = source.video.size.width * source.video.size.height
    return (pixels > 20_000_000 ? 3.5e9 : 2e9) / (pixels * max(source.video.frameRate, 24))
  }

  /// Every frame since the last keyframe has to be decoded first. When that would take more than
  /// half a second, use a keyframe near the requested time instead.
  private func landing(for target: Double, _ mode: SeekMode) -> Double {
    let wanted = Microseconds(seconds: target)
    guard mode != .exact, let before = source.keyframes.last(where: { $0 <= wanted })?.seconds else { return target }
    let next = source.keyframes.first { $0 > wanted }?.seconds
    if (target - before) / decodingSpeed < 0.5 { return target }
    if mode == .step {
      let here = currentTime
      if target > here && before <= here + 0.5 { return next ?? target }
      if target < here { return before }
    }
    guard let next else { return before }
    return target - before < next - target ? before : next
  }

  // MARK: Out of sight

  /// Decoding is by far the most expensive part, so it stops while the window cannot be seen.
  private func visibilityChanged(_ visible: Bool) {
    restTask?.cancel()
    if visible {
      if resting { resume() }
      return
    }
    restTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.restDelay))
      guard let self, !Task.isCancelled, clockValid, clock.rate > 0, !resting else { return }
      resting = true
      video.rest()
      wake.hold(false)  // The display may sleep. Core Audio keeps the Mac awake for the sound.
    }
  }
  /// The clock kept running, so the picture has to catch up with it from the last keyframe, or wait
  /// for the next one if that comes sooner. The old picture stays until then.
  private func resume() {
    resting = false
    wake.hold(wantsPlay && keepsAwake)
    let now = min(currentTime, max(0, duration - 0.05)), wanted = Microseconds(seconds: now)
    guard clock.rate > 0 else { return video.start(generation, at: wanted) }
    let before = source.keyframes.last { $0 <= wanted }?.seconds ?? 0
    let next = source.keyframes.first { $0 > wanted }?.seconds ?? .infinity
    let catchingUp = (now - before) / max(decodingSpeed / Double(rate) - 1, 0.1) + 0.15
    let target = catchingUp < (next - now) / Double(rate) ? min(now + catchingUp * Double(rate), duration - 0.05) : next
    video.start(generation, at: Microseconds(seconds: target), joinsClock: true)
  }

  // MARK: Clock

  private func begin(at time: Double) {
    resting = false
    generation += 1
    position = time
    clockValid = false
    videoReady = false
    audioReady = audio == nil
    isBuffering = true
    hasEnded = false
    clock.setRate(0, time: CMTime(seconds: time, preferredTimescale: 1_000_000))
    video.start(generation, at: Microseconds(seconds: time))
    audio?.start(generation, at: time)
  }

  /// The only place that starts the clock.
  private func runClock() {
    guard videoReady, audioReady, !hasEnded else { return }
    if !clockValid {
      clockValid = true
      isBuffering = false
    }
    if wantsPlay { clock.rate = rate }
    video.clockChanged(generation)
    onChange?()
  }

  private func restartAudio() {
    guard let audio, generation > 0, !hasEnded else { return }
    if clockValid {
      audio.start(-1, at: clock.currentTime().seconds)  // -1: nobody waits for this one.
    } else {
      audioReady = false
      audio.start(generation, at: position)
    }
  }

  private func handle(_ event: VideoFeeder.Event, _ generation: Int) {
    guard generation == self.generation else { return }
    switch event {
    case .picture: onChange?()
    case .ready:
      videoReady = true
      runClock()
    case .finished: break
    case .starved:
      rebuffers += 1
      begin(at: currentTime)
      onChange?()
    case .failed(let message):
      wantsPlay = false
      isBuffering = false
      wake.hold(false)
      clock.rate = 0
      onFailure?(message)
    }
  }

  private func reachedEnd() {
    guard clockValid, !hasEnded, clock.rate > 0 else { return }
    clock.rate = 0
    hasEnded = true
    wantsPlay = false
    wake.hold(false)
    onChange?()
  }
}
