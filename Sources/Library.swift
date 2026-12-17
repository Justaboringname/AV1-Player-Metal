import AppKit

// Keep paths in the current user's preferences, outside the app bundle and source.
enum RecentVideos {
  static let key = "RecentLocalVideos"
  static let formats = ["mp4", "m4v", "mov"]
  private static let infoKey = "RecentVideoDetails"
  static var files: [URL] {
    (UserDefaults.standard.stringArray(forKey: key) ?? []).prefix(12).map {
      URL(fileURLWithPath: $0)
    }
  }
  private static var details: [String: String] {
    UserDefaults.standard.dictionary(forKey: infoKey) as? [String: String] ?? [:]
  }
  static func subtitle(_ file: URL) -> String {
    details[file.path] ?? file.pathExtension.uppercased()
  }

  // Do not open files or wake external drives just to populate the chooser.
  static func remember(_ url: URL, size: CGSize, fps: Float, seconds: Double, bytes: Int) {
    let path = url.standardizedFileURL.path
    let paths = Array(([path] + files.map(\.path).filter { $0 != path }).prefix(12))
    var specs = [String]()
    if size.width > 0 && size.height > 0 && size.width < 1e6 && size.height < 1e6 {
      specs.append("\(Int(size.width)) × \(Int(size.height))")
    }
    if fps > 0 && fps < 10000 { specs.append("\(Int(fps.rounded())) fps") }
    if seconds.isFinite && seconds > 0 && seconds < 1e9 {
      specs.append(
        String(format: "%d:%02d", Int(seconds.rounded()) / 60, Int(seconds.rounded()) % 60))
    }
    specs.append(url.pathExtension.uppercased())
    if bytes > 0 {
      specs.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
    }
    var info = details.filter { paths.contains($0.key) }
    info[path] = specs.joined(separator: "   ·   ")
    UserDefaults.standard.set(paths, forKey: key)
    UserDefaults.standard.set(info, forKey: infoKey)
  }
  static func clear() {
    UserDefaults.standard.removeObject(forKey: key)
    UserDefaults.standard.removeObject(forKey: infoKey)
  }
}

private func label(
  _ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor = .labelColor
) -> NSTextField {
  let view = NSTextField(labelWithString: text)
  view.font = .systemFont(ofSize: size, weight: weight)
  view.textColor = color
  view.lineBreakMode = .byTruncatingMiddle
  view.maximumNumberOfLines = 1
  return view
}

private final class VideoRow: NSButton {
  let file: URL
  private let titleText: NSTextField
  private let subtitle: NSTextField
  private let glyph = NSImageView()
  private let actionImage = NSImageView()
  private var tracking: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  override var isFlipped: Bool { true }
  init(_ url: URL) {
    file = url
    titleText = label(url.deletingPathExtension().lastPathComponent, size: 15, weight: .semibold)
    subtitle = label(
      RecentVideos.subtitle(url), size: 12, weight: .medium, color: .secondaryLabelColor)
    super.init(frame: .zero)
    isBordered = false
    title = ""
    setAccessibilityLabel("播放 " + url.lastPathComponent)
    toolTip = url.path
    glyph.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
    glyph.contentTintColor = NSColor(calibratedRed: 0.78, green: 0.76, blue: 1, alpha: 1)
    actionImage.image = NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: nil)
    actionImage.contentTintColor = .white
    for icon in [glyph, actionImage] { icon.imageScaling = .scaleProportionallyUpOrDown }
    [titleText, subtitle, glyph, actionImage].forEach { addSubview($0) }
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func updateTrackingAreas() {
    if let t = tracking { removeTrackingArea(t) }
    tracking = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(tracking!)
    super.updateTrackingAreas()
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func layout() {
    super.layout()
    glyph.frame = NSRect(x: 26, y: 21, width: 30, height: 30)
    titleText.frame = NSRect(x: 82, y: 15, width: bounds.width - 150, height: 22)
    subtitle.frame = NSRect(x: 82, y: 40, width: bounds.width - 150, height: 19)
    actionImage.frame = NSRect(x: bounds.width - 52, y: 21, width: 30, height: 30)
  }
  override func draw(_ rect: NSRect) {
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 15, yRadius: 15)
    NSColor.white.withAlphaComponent(isHighlighted ? 0.17 : hovered ? 0.12 : 0.065).setFill()
    shape.fill()
    NSColor.white.withAlphaComponent(0.09).setStroke()
    shape.stroke()
    let tile = NSBezierPath(
      roundedRect: NSRect(x: 15, y: 12, width: 52, height: 48), xRadius: 10, yRadius: 10)
    NSColor(calibratedRed: 0.36, green: 0.29, blue: 0.68, alpha: 0.32).setFill()
    tile.fill()
  }
}

final class LibraryView: NSView {
  var play: ((URL) -> Void)?
  var browse: (() -> Void)?
  private let brand = NSImageView()
  private let heading = label("AV1 Player", size: 26, weight: .bold)
  private let loading = label(
    "正在打开…  按 Esc 取消", size: 12, weight: .medium, color: .secondaryLabelColor)
  var isLoading = false {
    didSet {
      loading.isHidden = !isLoading
      needsLayout = true
    }
  }
  private let recent = label("最近打开", size: 14, weight: .semibold, color: .secondaryLabelColor)
  private let action = NSButton(title: "打开文件…", target: nil, action: nil)
  private let clearButton = NSButton(title: "清除记录", target: nil, action: nil)
  private let list = NSScrollView()
  private let rows = FlippedView()
  private let hint = label(
    "将视频拖到这里，或按 ⌘O 选择文件", size: 14, weight: .medium, color: .secondaryLabelColor)
  private let dropIcon = NSImageView()
  private var highlight = false { didSet { needsDisplay = true } }
  private var dropRect: NSRect {
    NSRect(
      x: 32, y: rows.subviews.isEmpty ? 124 : bounds.height - 112, width: bounds.width - 64,
      height: rows.subviews.isEmpty ? bounds.height - 154 : 84)
  }
  override var isFlipped: Bool { true }
  private final class FlippedView: NSView { override var isFlipped: Bool { true } }
  override init(frame: NSRect) {
    super.init(frame: frame)
    appearance = NSAppearance(named: .darkAqua)
    autoresizingMask = [.width, .height]
    brand.image = NSApp.applicationIconImage
    brand.imageScaling = .scaleProportionallyUpOrDown
    action.target = self
    action.action = #selector(choose)
    action.bezelStyle = .rounded
    action.controlSize = .large
    action.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    action.imagePosition = .imageLeading
    clearButton.isBordered = false
    clearButton.font = .systemFont(ofSize: 12)
    clearButton.contentTintColor = .secondaryLabelColor
    clearButton.target = self
    clearButton.action = #selector(clear)
    list.documentView = rows
    list.drawsBackground = false
    list.hasVerticalScroller = true
    list.autohidesScrollers = true
    list.scrollerStyle = .overlay
    dropIcon.image = NSImage(
      systemSymbolName: "arrow.down.to.line.compact", accessibilityDescription: nil)
    dropIcon.contentTintColor = .secondaryLabelColor
    dropIcon.imageScaling = .scaleProportionallyUpOrDown
    hint.alignment = .center
    loading.isHidden = true
    [brand, heading, loading, recent, action, clearButton, list, hint, dropIcon].forEach {
      addSubview($0)
    }
    registerForDraggedTypes([.fileURL])
    reload()
  }
  required init?(coder: NSCoder) { fatalError() }
  private func reload() {
    rows.subviews.forEach { $0.removeFromSuperview() }
    for url in RecentVideos.files {
      let r = VideoRow(url)
      r.target = self
      r.action = #selector(openRow(_:))
      rows.addSubview(r)
    }
    let empty = rows.subviews.isEmpty
    list.isHidden = empty
    clearButton.isHidden = empty
    recent.isHidden = empty
    needsLayout = true
    needsDisplay = true
  }
  override func layout() {
    super.layout()
    let w = bounds.width
    brand.frame = NSRect(x: 22, y: 26, width: 78, height: 78)
    heading.frame = NSRect(x: 107, y: isLoading ? 36 : 47, width: w - 300, height: 37)
    loading.frame = NSRect(x: 108, y: 74, width: w - 300, height: 18)
    action.frame = NSRect(x: w - 170, y: 44, width: 142, height: 42)
    recent.frame = NSRect(x: 34, y: 121, width: 150, height: 22)
    clearButton.frame = NSRect(x: w - 108, y: 119, width: 80, height: 24)
    list.frame = NSRect(x: 31, y: 153, width: w - 62, height: max(0, bounds.height - 281))
    rows.frame = NSRect(
      x: 0, y: 0, width: list.contentSize.width, height: CGFloat(rows.subviews.count * 80))
    for (i, v) in rows.subviews.enumerated() {
      v.frame = NSRect(x: 0, y: CGFloat(i * 80), width: rows.bounds.width, height: 72)
    }
    let d = dropRect
    hint.frame = NSRect(x: d.minX + 4, y: d.midY + 4, width: d.width - 8, height: 23)
    dropIcon.frame = NSRect(x: d.midX - 13, y: d.midY - 28, width: 26, height: 25)
  }
  override func draw(_ rect: NSRect) {
    let base = NSColor(srgbRed: 0.076, green: 0.077, blue: 0.10, alpha: 1)
    NSGradient(
      starting: NSColor(srgbRed: 0.159, green: 0.143, blue: 0.226, alpha: 1), ending: base)!.draw(
        in: bounds, angle: 56)
    let d = NSBezierPath(roundedRect: dropRect, xRadius: 14, yRadius: 14)
    d.setLineDash([5, 5], count: 2, phase: 0)
    NSColor.white.withAlphaComponent(highlight ? 0.75 : 0.22).setStroke()
    d.stroke()
  }
  @objc private func clear() {
    RecentVideos.clear()
    reload()
  }
  @objc private func openRow(_ sender: VideoRow) { play?(sender.file) }
  @objc private func choose() { browse?() }
  override func mouseDown(with event: NSEvent) {
    if dropRect.contains(convert(event.locationInWindow, from: nil)) { browse?() }
  }
  private func dropURL(_ sender: NSDraggingInfo) -> URL? {
    let items =
      sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    return items?.first(where: { RecentVideos.formats.contains($0.pathExtension.lowercased()) })
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    highlight = dropURL(sender) != nil
    return highlight ? .copy : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { highlight = false }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    highlight = false
    guard let url = dropURL(sender) else { return false }
    play?(url)
    return true
  }
}
