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
    Preview.removeExcept(paths.map { URL(fileURLWithPath: $0) })
  }
  static func remove(_ url: URL) {
    let paths = files.filter { $0 != url }.map(\.path)
    UserDefaults.standard.set(paths, forKey: key)
    UserDefaults.standard.set(details.filter { paths.contains($0.key) }, forKey: infoKey)
    Preview.removeExcept(files)
  }
  static func clear() {
    UserDefaults.standard.removeObject(forKey: key)
    UserDefaults.standard.removeObject(forKey: infoKey)
    Preview.removeExcept([])
  }
}

// Keep technical suffixes in the metadata line. The file on disk stays unchanged.
private struct Caption {
  let name: String
  let details: String
  init(_ file: URL) {
    let full = file.deletingPathExtension().lastPathComponent
    let info = RecentVideos.subtitle(file)
    let short = full.replacingOccurrences(
      of: #"(?i)(?:[-_ ]+(?:[248]K|HDR10|HDR|SDR|AV1|VP9|HEVC|[0-9]+FPS))+$"#,
      with: "", options: .regularExpression)
    name = short.isEmpty ? full : short
    let suffix = full.dropFirst(name.count).split { "-_ ".contains($0) }.joined(separator: " ")
    let fields = info.components(separatedBy: "   ·   ").filter {
      $0 != file.pathExtension.uppercased() && !(suffix.contains("K") && $0.contains("×"))
    }
    details = ([suffix] + fields).filter { !$0.isEmpty }.joined(separator: "   ·   ")
  }
}

private func drawText(
  _ string: String, _ frame: NSRect, _ size: CGFloat,
  _ weight: NSFont.Weight, _ opacity: CGFloat = 1
) {
  let style = NSMutableParagraphStyle()
  style.lineBreakMode = .byTruncatingTail
  let attributes: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: size, weight: weight), .paragraphStyle: style,
    .foregroundColor: NSColor.white.withAlphaComponent(opacity),
  ]
  (string as NSString).draw(in: frame, withAttributes: attributes)
}

private final class VideoCover: NSButton {
  let file: URL
  private let caption: Caption
  private let featured: Bool
  private var poster: NSImage?
  private var tracking: NSTrackingArea?
  private var hovered = false { didSet { needsDisplay = true } }
  override var isFlipped: Bool { false }
  init(_ url: URL, featured: Bool) {
    file = url
    caption = Caption(url)
    self.featured = featured
    super.init(frame: .zero)
    title = ""
    isBordered = false
    setAccessibilityLabel("播放 " + url.lastPathComponent)
    setAccessibilityHelp(RecentVideos.subtitle(url))
    if !featured { toolTip = url.lastPathComponent + "\n" + RecentVideos.subtitle(url) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(updated(_:)),
      name: .previewReady, object: nil)
    load()
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func updated(_ event: Notification) {
    if let url = event.object as? URL, url.standardizedFileURL == file.standardizedFileURL {
      load()
    }
  }
  private func load() {
    Preview.load(file) { [weak self] image in
      self?.poster = image
      self?.needsDisplay = true
    }
  }
  override func updateTrackingAreas() {
    if let t = tracking { removeTrackingArea(t) }
    let area = NSTrackingArea(
      rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = area
    addTrackingArea(area)
    super.updateTrackingAreas()
  }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  private func picture(_ r: NSRect) {
    NSColor(white: 0.105, alpha: 1).setFill()
    r.fill()
    if let p = poster, p.size.width > 0, p.size.height > 0 {
      let scale = max(r.width / p.size.width, r.height / p.size.height)
      let width = r.width / scale
      let height = r.height / scale
      let src = NSRect(
        x: (p.size.width - width) * 0.5, y: (p.size.height - height) * 0.5, width: width,
        height: height)
      p.draw(in: r, from: src, operation: .copy, fraction: 1)
    } else {
      let d: CGFloat = featured ? 58 : 26
      let icon = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
      icon?.draw(
        in: NSRect(x: r.midX - d / 2, y: r.midY - d * 0.38, width: d, height: d * 0.76),
        from: .zero, operation: .sourceOver, fraction: 0.32)
    }
  }
  private func playIcon(_ x: CGFloat, _ y: CGFloat, _ diameter: CGFloat) {
    let circle = NSBezierPath(ovalIn: NSRect(x: x, y: y, width: diameter, height: diameter))
    NSColor.white.withAlphaComponent(isHighlighted ? 0.68 : 0.98).setFill()
    circle.fill()
    let symbol = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)!
      .withSymbolConfiguration(.init(pointSize: 24, weight: .semibold))!
      .withSymbolConfiguration(.init(paletteColors: [.black]))!
    let d = diameter * 0.45
    symbol.draw(
      in: NSRect(
        x: x + diameter * 0.535 - d / 2, y: y + diameter * 0.5 - d / 2, width: d, height: d),
      from: .zero, operation: .sourceOver, fraction: 1)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard bounds.width > 0, bounds.height > 0 else { return }
    if !featured {
      let r = NSRect(x: 1, y: 25, width: bounds.width - 2, height: bounds.height - 26)
      NSGraphicsContext.saveGraphicsState()
      NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).addClip()
      picture(r)
      if hovered || isHighlighted { playIcon(r.midX - 16, r.midY - 16, 32) }
      NSGraphicsContext.restoreGraphicsState()
      drawText(caption.name, NSRect(x: 2, y: 0, width: bounds.width - 4, height: 20), 13, .medium)
      return
    }
    picture(bounds)
    let w = bounds.width
    let h = bounds.height
    let textShade = NSGradient(colors: [
      NSColor.black.withAlphaComponent(0.94),
      .black.withAlphaComponent(0.61), .black.withAlphaComponent(0.17),
      .black.withAlphaComponent(0),
    ])!
    textShade.draw(in: NSRect(x: 0, y: 0, width: w, height: min(h * 0.62, 225)), angle: 90)
    NSGradient(starting: .black.withAlphaComponent(0), ending: .black.withAlphaComponent(0.44))!
      .draw(in: NSRect(x: 0, y: h - 86, width: w, height: 86), angle: 90)
    let d: CGFloat = hovered && !isHighlighted ? 54 : 52
    playIcon(55 - d / 2, 55 - d / 2, d)
    let lines = !caption.details.isEmpty
    let available = w - (w < 645 ? 225 : 302)
    drawText(
      caption.name, NSRect(x: 98, y: lines ? 49 : 34, width: available, height: 39),
      w > 600 ? 29 : 24, .bold)
    if lines {
      drawText(
        caption.details, NSRect(x: 99, y: 24, width: available, height: 21), 13, .medium, 0.8)
    }
  }
}

private final class Shelf: NSScrollView {
  override func scrollWheel(with event: NSEvent) {
    if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let doc = documentView {
      let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 30
      let maxX = max(0, doc.frame.width - contentSize.width)
      contentView.scroll(
        to: NSPoint(
          x: min(maxX, max(0, contentView.bounds.minX - event.scrollingDeltaY * factor)), y: 0))
      reflectScrolledClipView(contentView)
    } else {
      super.scrollWheel(with: event)
    }
  }
}

final class LibraryView: NSView {
  var play: ((URL) -> Void)?
  var browse: (() -> Void)?
  var resized: (() -> Void)?
  private let openButton = NSButton(title: "打开视频…", target: nil, action: nil)
  private let more = NSButton(title: "", target: nil, action: nil)
  private let empty = NSTextField(labelWithString: "或将视频拖到这里")
  private let loading = NSTextField(labelWithString: "正在打开…")
  private let shelf = Shelf()
  private let strip = NSView()
  private var main: VideoCover?
  private var highlight = false {
    didSet {
      layer?.borderColor = NSColor.controlAccentColor.cgColor
      layer?.borderWidth = highlight ? 4 : 0
    }
  }
  var isLoading = false { didSet { loading.isHidden = !isLoading } }
  var preferredSize: NSSize {
    NSSize(width: main == nil ? 540 : 760, height: main == nil ? 300 : shelf.isHidden ? 414 : 570)
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    appearance = NSAppearance(named: .darkAqua)
    wantsLayer = true
    autoresizingMask = [.width, .height]
    openButton.target = self
    openButton.action = #selector(choose)
    openButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
    openButton.imagePosition = .imageLeading
    openButton.controlSize = .large
    openButton.toolTip = "打开视频 (⌘O)"
    openButton.setAccessibilityLabel("打开视频…")
    openButton.contentTintColor = .white
    openButton.attributedTitle = NSAttributedString(
      string: "打开视频…",
      attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: NSColor.white,
      ])
    more.contentTintColor = .white
    more.target = self
    more.action = #selector(options)
    more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "更多操作")
    more.imagePosition = .imageOnly
    more.controlSize = .large
    more.setAccessibilityLabel("更多操作")
    if #available(macOS 26.0, *) {
      openButton.bezelStyle = .glass
      more.bezelStyle = .glass
    }
    loading.isHidden = true
    for field in [empty, loading] {
      field.font = .systemFont(ofSize: 13, weight: .medium)
      field.alignment = .center
      field.textColor = NSColor.white.withAlphaComponent(0.77)
    }
    shelf.documentView = strip
    shelf.drawsBackground = false
    shelf.hasHorizontalScroller = true
    shelf.autohidesScrollers = true
    shelf.scrollerStyle = .overlay
    shelf.scrollerKnobStyle = .light
    [shelf, more, openButton, empty, loading].forEach { addSubview($0) }
    registerForDraggedTypes([.fileURL])
    reload()
  }
  required init?(coder: NSCoder) { fatalError() }
  func reload() {
    main?.removeFromSuperview()
    main = nil
    strip.subviews.forEach { $0.removeFromSuperview() }
    let files = RecentVideos.files
    for (i, url) in files.enumerated() {
      let c = VideoCover(url, featured: i == 0)
      c.target = self
      c.action = #selector(openCover(_:))
      c.menu = menu(forFile: url)
      if i == 0 {
        main = c
        addSubview(c, positioned: .below, relativeTo: nil)
      } else {
        strip.addSubview(c)
      }
    }
    shelf.isHidden = files.count <= 1
    more.isHidden = files.isEmpty
    empty.isHidden = !files.isEmpty
    needsLayout = true
    needsDisplay = true
    resized?()
  }
  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    let base: CGFloat = shelf.isHidden ? 0 : 156
    main?.frame = NSRect(x: 0, y: base, width: w, height: max(0, h - base))
    let compact = main != nil && w < 645
    let position: NSControl.ImagePosition = compact ? .imageOnly : .imageLeading
    if openButton.imagePosition != position { openButton.imagePosition = position }
    let controlWidth: CGFloat = compact ? 38 : 116
    openButton.frame =
      main == nil
      ? NSRect(x: w / 2 - 72, y: h / 2 - 9, width: 144, height: 39)
      : NSRect(x: w - 72 - controlWidth, y: base + 36, width: controlWidth, height: 38)
    more.frame = NSRect(x: w - 62, y: base + 36, width: 38, height: 38)
    empty.frame = NSRect(x: 0, y: h / 2 - 47, width: w, height: 22)
    loading.frame = NSRect(x: w / 2 - 60, y: h - 50, width: 120, height: 23)
    shelf.frame = NSRect(x: 0, y: 0, width: w, height: base)
    strip.frame = NSRect(
      x: 0, y: 0, width: max(w, CGFloat(strip.subviews.count) * 192 + 38), height: base)
    for (i, c) in strip.subviews.enumerated() {
      c.frame = NSRect(x: 26 + CGFloat(i) * 192, y: 13, width: 178, height: 125)
    }
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor(white: 0.045, alpha: 1).setFill()
    bounds.fill()
  }
  @objc func clear() {
    RecentVideos.clear()
    reload()
  }
  @objc private func removeFile(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else { return }
    RecentVideos.remove(url)
    reload()
  }
  @objc private func reveal(_ sender: NSMenuItem) {
    if let url = sender.representedObject as? URL {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }
  private func menu(forFile url: URL) -> NSMenu {
    let m = NSMenu()
    let info = m.addItem(withTitle: RecentVideos.subtitle(url), action: nil, keyEquivalent: "")
    info.isEnabled = false
    m.addItem(.separator())
    for (title, action) in [
      ("在访达中显示", #selector(reveal(_:))), ("从最近打开中移除", #selector(removeFile(_:))),
      ("清除最近打开记录", #selector(clear)),
    ] {
      let item = m.addItem(withTitle: title, action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = url
    }
    return m
  }
  @objc private func options() {
    main?.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height), in: more)
  }
  @objc private func openCover(_ sender: VideoCover) { play?(sender.file) }
  @objc private func choose() { browse?() }
  func startFirst() {
    if let file = main?.file { play?(file) } else { browse?() }
  }
  private func dropURL(_ sender: NSDraggingInfo) -> URL? {
    let items =
      sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL]
    return items?.first(where: { RecentVideos.formats.contains($0.pathExtension.lowercased()) })
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    highlight = dropURL(sender) != nil
    return highlight ? .copy : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    highlight = false
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    draggingExited(sender)
    guard let url = dropURL(sender) else { return false }
    play?(url)
    return true
  }
}
