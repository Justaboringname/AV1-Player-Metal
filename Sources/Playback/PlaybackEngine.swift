import AVFoundation
import AppKit

enum SeekMode {
  /// Land on this exact time.
  case exact
  /// The slider: land close by when an exact seek would keep the user waiting.
  case quick
  /// Skip buttons: like quick, but always move in the direction asked for.
  case step
}

/// What the interface sees of a player. The interface states what the user wants; each engine
/// decides when its clock may run. Nothing outside an engine touches that clock.
@MainActor
protocol PlaybackEngine: AnyObject {
  var view: NSView { get }
  var duration: Double { get }
  var currentTime: Double { get }
  /// The user's wish. Stays true while buffering, so a pause during buffering is honored.
  var wantsPlay: Bool { get }
  var isBuffering: Bool { get }
  var hasEnded: Bool { get }
  var rate: Float { get set }
  var volume: Float { get set }
  var isMuted: Bool { get set }
  var gravity: AVLayerVideoGravity { get set }
  /// Whether playing keeps the display on. False for previews.
  var keepsAwake: Bool { get set }
  var statistics: PlaybackStatistics { get }
  var onChange: (() -> Void)? { get set }
  var onFailure: ((String) -> Void)? { get set }

  func play()
  func pause()
  func seek(to time: Double, _ mode: SeekMode)
  /// Release everything. The engine cannot be used afterwards.
  func stop()
}

struct PlaybackStatistics {
  var decoder = ""
  var shown = 0
  var dropped = 0
  /// Times the picture jumped ahead because decoding could not keep up.
  var skips = 0
  var rebuffers = 0
}

/// Keeps the display awake while something plays.
@MainActor
final class WakeLock {
  private var token: NSObjectProtocol?
  func hold(_ on: Bool) {
    if on, token == nil {
      token = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Video playback")
    } else if !on, let held = token {
      ProcessInfo.processInfo.endActivity(held)
      token = nil
    }
  }
}

/// A black view with one video layer, rotated the way the file asks for.
final class VideoSurface: NSView {
  let videoLayer: CALayer
  /// Called when the video layer covers a different number of screen pixels.
  var onResize: (() -> Void)?
  /// Called when the window is covered, minimized or on another space, and when it is back.
  var onVisibility: ((Bool) -> Void)?
  /// For tests, whose windows stay behind the desktop picture.
  static var ignoresOcclusion = false
  private let rotation: CGAffineTransform
  private var occlusion: NSObjectProtocol?

  init(_ layer: CALayer, transform: CGAffineTransform = .identity) {
    videoLayer = layer
    // Only the rotation or mirroring matters here: layout does the placing.
    rotation = CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0)
    super.init(frame: .zero)
    wantsLayer = true
    self.layer?.backgroundColor = .black
    self.layer?.addSublayer(layer)
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let sideways = abs(rotation.b) > abs(rotation.a)
    videoLayer.setAffineTransform(.identity)
    videoLayer.bounds = CGRect(
      origin: .zero,
      size: sideways ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
    videoLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    videoLayer.setAffineTransform(rotation)
    CATransaction.commit()
    onResize?()
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    occlusion = nil
    guard let window, !Self.ignoresOcclusion else { return }
    occlusion = NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        guard let window = note.object as? NSWindow else { return }
        self?.onVisibility?(window.occlusionState.contains(.visible))
      }
    }
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    onResize?()
  }
  /// The size of the video layer in screen pixels. Before it is in a window, the largest screen's.
  var pixelSize: CGSize {
    let size = videoLayer.bounds.size
    if let window, size.width > 0, size.height > 0 {
      return CGSize(width: size.width * window.backingScaleFactor, height: size.height * window.backingScaleFactor)
    }
    let screens = NSScreen.screens.map {
      CGSize(width: $0.frame.width * $0.backingScaleFactor, height: $0.frame.height * $0.backingScaleFactor)
    }
    return screens.max { $0.width * $0.height < $1.width * $1.height } ?? CGSize(width: 1e5, height: 1e5)
  }
}
