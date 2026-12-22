import AVFoundation
import AppKit

/// AV1 on Macs without a hardware decoder. A render synchronizer is the only clock; it follows
/// the audio device, or the host clock for silent files.
@MainActor
final class SoftwareEngine: PlaybackEngine {
  let view: NSView
  let duration: Double
  private(set) var wantsPlay = false
  private(set) var isBuffering = true
  private(set) var hasEnded = false
  var onChange: (() -> Void)?
  var onFailure: ((String) -> Void)?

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
  private var endObserver: Any?
  private var observers: [NSObjectProtocol] = []

  init(source: MediaSource) {
    self.source = source
    duration = source.duration
    view = VideoSurface(layer, transform: source.video.transform)
    clock.delaysRateChangeUntilHasSufficientMediaData = false
    let renderer = layer.sampleBufferRenderer
    clock.addRenderer(renderer)
    video = VideoFeeder(source: source, renderer: renderer, timebase: clock.timebase) {
      [weak self] generation, event in
      DispatchQueue.main.async { self?.handle(event, generation) }
    }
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
    set { layer.videoGravity = newValue }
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

  /// Every frame since the last keyframe has to be decoded first. When that would take more than
  /// half a second, use a keyframe near the requested time instead.
  private func landing(for target: Double, _ mode: SeekMode) -> Double {
    let wanted = Microseconds(seconds: target)
    guard mode != .exact, let before = source.keyframes.last(where: { $0 <= wanted })?.seconds else { return target }
    let next = source.keyframes.first { $0 > wanted }?.seconds
    let pixels = source.video.size.width * source.video.size.height * max(source.video.frameRate, 24)
    if (target - before) * pixels / 2.2e9 < 0.5 { return target }
    if mode == .step {
      let here = currentTime
      if target > here && before <= here + 0.5 { return next ?? target }
      if target < here { return before }
    }
    guard let next else { return before }
    return target - before < next - target ? before : next
  }

  // MARK: Clock

  private func begin(at time: Double) {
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
