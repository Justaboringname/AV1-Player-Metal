import AVFoundation
import AppKit

// The custom decoder uses AVPlayer only as an audio clock. Keep this bar and
// the picture as siblings in the document window, even during full screen.
final class PlaybackBar: NSView {
  private let player: AVPlayer
  private let duration: Double
  private let playButton = NSButton()
  private let back = NSButton()
  private let forward = NSButton()
  private let sound = NSButton()
  private let fullscreen = NSButton()
  private let speed = NSButton()
  private let volume = NSSlider()
  private let position = NSSlider()
  private let elapsed = NSTextField(labelWithString: "0:00")
  private let end = NSTextField(labelWithString: "")
  private var iconState = ""
  private var scrubbing = false
  private var selectingSpeed = false
  var toggleWindow: (() -> Void)?
  var interacting: Bool { scrubbing || selectingSpeed }
  init(player: AVPlayer, seconds: Double, in host: NSView) {
    self.player = player
    duration = seconds.isFinite ? max(0.1, seconds) : 0.1
    let width = min(496, host.bounds.width - 24)
    super.init(
      frame: NSRect(x: round((host.bounds.width - width) / 2), y: 30, width: width, height: 94))
    autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
    appearance = NSAppearance(named: .darkAqua)
    wantsLayer = true
    layer?.cornerRadius = 22
    layer?.cornerCurve = .continuous
    layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.84).cgColor
    layer?.borderColor = NSColor.white.withAlphaComponent(0.19).cgColor
    layer?.borderWidth = 0.75
    for field in [elapsed, end] {
      field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
      field.textColor = NSColor.white.withAlphaComponent(0.8)
      field.alignment = .center
      addSubview(field)
    }
    end.stringValue = Self.format(duration.rounded())
    func button(
      _ b: NSButton, _ action: Selector, _ name: String, _ symbol: String, _ size: CGFloat
    ) {
      b.isBordered = false
      b.title = ""
      b.imagePosition = .imageOnly
      b.contentTintColor = .white
      b.focusRingType = .none
      b.target = self
      b.action = action
      b.setAccessibilityLabel(name)
      b.toolTip = name
      b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
      addSubview(b)
    }
    button(playButton, #selector(togglePlayback), "播放或暂停", "play.fill", 24)
    button(back, #selector(skip(_:)), "后退 5 秒", "gobackward.5", 19)
    button(forward, #selector(skip(_:)), "前进 5 秒", "goforward.5", 19)
    button(sound, #selector(mute), "静音", "speaker.wave.2.fill", 14)
    button(
      fullscreen, #selector(toggleFullScreen), "切换全屏", "arrow.up.left.and.arrow.down.right", 16)
    button(speed, #selector(rates), "播放速度", "speedometer", 17)
    for slider in [volume, position] {
      slider.controlSize = .small
      slider.trackFillColor = .white
      slider.minValue = 0
      slider.focusRingType = .none
      slider.target = self
      slider.isContinuous = true
      addSubview(slider)
    }
    volume.maxValue = 1
    volume.action = #selector(changeLevel)
    volume.setAccessibilityLabel("音量")
    position.maxValue = duration
    position.action = #selector(scrub)
    position.setAccessibilityLabel("进度")
    host.addSubview(self, positioned: .above, relativeTo: nil)
    refresh(playing: false)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    let mid = bounds.midX
    let w = bounds.width
    sound.frame = NSRect(x: 11, y: 44, width: 34, height: 38)
    volume.frame = NSRect(x: 46, y: 53, width: 80, height: 20)
    back.frame = NSRect(x: mid - 72, y: 43, width: 40, height: 40)
    playButton.frame = NSRect(x: mid - 21, y: 42, width: 42, height: 42)
    forward.frame = NSRect(x: mid + 32, y: 43, width: 40, height: 40)
    speed.frame = NSRect(x: w - 93, y: 43, width: 38, height: 40)
    fullscreen.frame = NSRect(x: w - 50, y: 43, width: 38, height: 40)
    let margin: CGFloat = duration >= 3600 ? 72 : 58
    elapsed.frame = NSRect(x: 6, y: 15, width: margin - 6, height: 17)
    end.frame = NSRect(x: w - margin, y: 15, width: margin - 6, height: 17)
    position.frame = NSRect(x: margin, y: 14, width: w - 2 * margin, height: 20)
  }
  private static func format(_ seconds: Double) -> String {
    let n = Int(max(0, seconds))
    return n >= 3600
      ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
      : String(format: "%d:%02d", n / 60, n % 60)
  }
  func refresh(playing: Bool) {
    if NSEvent.pressedMouseButtons & 1 == 0 { scrubbing = false }
    if !scrubbing {
      let t = player.currentTime().seconds
      if t.isFinite {
        position.doubleValue = t
        elapsed.stringValue = Self.format(t)
      }
    }
    let mute = player.isMuted || player.volume == 0
    volume.floatValue = player.isMuted ? 0 : player.volume
    let full = window?.styleMask.contains(.fullScreen) == true
    let state = "\(playing)-\(full)-\(mute)"
    guard state != iconState else { return }
    iconState = state
    func icon(_ symbol: String, _ size: CGFloat) -> NSImage? {
      NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }
    playButton.image = icon(playing ? "pause.fill" : "play.fill", 24)
    fullscreen.image = icon(
      full ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", 16)
    sound.image = icon(mute ? "speaker.slash.fill" : "speaker.wave.2.fill", 14)
  }
  @objc func togglePlayback() {
    if player.rate > 0 {
      player.pause()
      return
    }
    if player.currentTime().seconds >= duration - 0.1 { player.seek(to: .zero) }
    player.play()
  }
  func seek(to target: Double) {
    let t = min(max(0, duration - 0.08), max(0, target))
    player.seek(
      to: CMTime(seconds: t, preferredTimescale: 60000), toleranceBefore: .zero,
      toleranceAfter: .zero)
  }
  @objc private func skip(_ sender: NSButton) {
    seek(to: player.currentTime().seconds + (sender === back ? -5 : 5))
  }
  @objc private func scrub() {
    let e = NSApp.currentEvent?.type
    scrubbing = (e == .leftMouseDragged || e == .leftMouseDown)
    elapsed.stringValue = Self.format(position.doubleValue)
    seek(to: position.doubleValue)
  }
  @objc private func mute() {
    if player.volume == 0 {
      player.volume = 1
      player.isMuted = false
    } else {
      player.isMuted.toggle()
    }
  }
  @objc private func changeLevel() {
    player.isMuted = false
    player.volume = volume.floatValue
  }
  @objc private func toggleFullScreen() { toggleWindow?() }
  func pressFullScreen() { fullscreen.performClick(nil) }
  @objc private func rates() {
    selectingSpeed = true
    defer { selectingSpeed = false }
    let menu = NSMenu()
    for r in [50, 75, 100, 125, 150, 200] {
      let label = r == 100 ? "正常" : String(format: "%g×", Double(r) / 100)
      let item = menu.addItem(withTitle: label, action: #selector(setSpeed(_:)), keyEquivalent: "")
      item.target = self
      item.tag = r
      item.state = Int(player.defaultRate * 100) == r ? .on : .off
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: speed.bounds.height), in: speed)
  }
  @objc private func setSpeed(_ item: NSMenuItem) {
    let rate = Float(item.tag) / 100
    player.defaultRate = rate
    if player.rate > 0 { player.rate = rate }
  }
}
