import AVFoundation
import AppKit

/// Everything macOS can decode itself, including AV1 on Macs with a hardware decoder.
@MainActor
final class SystemEngine: PlaybackEngine {
  let view: NSView
  let duration: Double
  private(set) var wantsPlay = false
  private(set) var hasEnded = false
  var onChange: (() -> Void)?
  var onFailure: ((String) -> Void)?

  private let player: AVPlayer
  private let layer: AVPlayerLayer
  private let wake = WakeLock()
  private var observers: [NSKeyValueObservation] = []
  private var endObserver: NSObjectProtocol?
  private var seekTarget: Double?
  private var seeking = false
  private var seekIsExact = true

  init(asset: AVAsset, duration: Double) {
    self.duration = duration
    player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    layer = AVPlayerLayer(player: player)
    view = VideoSurface(layer)
    let changed: @Sendable () -> Void = { [weak self] in
      DispatchQueue.main.async { self?.onChange?() }
    }
    observers = [
      player.observe(\.timeControlStatus) { _, _ in changed() },
      player.currentItem!.observe(\.status) { [weak self] item, _ in
        let message = item.status == .failed ? item.error?.localizedDescription ?? "无法播放这个文件。" : nil
        DispatchQueue.main.async {
          if let message { self?.onFailure?(message) } else { self?.onChange?() }
        }
      },
    ]
    endObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.hasEnded = true
        self?.wantsPlay = false
        self?.wake.hold(false)
        self?.onChange?()
      }
    }
  }

  func stop() {
    player.pause()
    observers.removeAll()
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    layer.player = nil
    wake.hold(false)
    onChange = nil
    onFailure = nil
    view.removeFromSuperview()
  }

  var isBuffering: Bool { player.currentItem?.status == .unknown || player.timeControlStatus == .waitingToPlayAtSpecifiedRate }
  var currentTime: Double {
    if hasEnded { return duration }
    return seekTarget ?? min(max(0, player.currentTime().seconds), duration)
  }
  var rate: Float = 1 {
    didSet {
      if wantsPlay { player.rate = rate }
      onChange?()
    }
  }
  var volume: Float {
    get { player.volume }
    set {
      player.volume = newValue
      onChange?()
    }
  }
  var isMuted: Bool {
    get { player.isMuted }
    set {
      player.isMuted = newValue
      onChange?()
    }
  }
  var gravity: AVLayerVideoGravity {
    get { layer.videoGravity }
    set { layer.videoGravity = newValue }
  }
  var statistics: PlaybackStatistics {
    let events = player.currentItem?.accessLog()?.events ?? []
    return PlaybackStatistics(
      decoder: "VideoToolbox", dropped: events.reduce(0) { $0 + max(0, $1.numberOfDroppedVideoFrames) })
  }

  var keepsAwake = true {
    didSet { player.preventsDisplaySleepDuringVideoPlayback = keepsAwake }
  }
  func play() {
    wantsPlay = true
    wake.hold(keepsAwake)
    if hasEnded { seek(to: 0, .exact) }
    player.rate = rate
    onChange?()
  }
  func pause() {
    wantsPlay = false
    wake.hold(false)
    player.pause()
    onChange?()
  }
  func seek(to time: Double, _ mode: SeekMode) {
    hasEnded = false
    seekTarget = min(max(0, time), max(0, duration - 0.05))
    seekIsExact = mode == .exact
    chase()
    onChange?()
  }
  /// One seek at a time, always continuing to the newest target.
  private func chase() {
    guard !seeking, let target = seekTarget else { return }
    seeking = true
    let slack = seekIsExact ? CMTime.zero : CMTime(seconds: 0.3, preferredTimescale: 600)
    player.seek(
      to: CMTime(seconds: target, preferredTimescale: 60_000), toleranceBefore: slack, toleranceAfter: slack
    ) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self else { return }
        self.seeking = false
        if self.seekTarget == target { self.seekTarget = nil } else { self.chase() }
        self.onChange?()
      }
    }
  }
}
