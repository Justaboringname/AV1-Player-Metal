import SwiftUI
import UniformTypeIdentifiers

/// The library: one film fills the window, the others wait in a row below it.
struct HomeView: View {
  @Environment(LibraryStore.self) private var library
  @Environment(DownloadCenter.self) private var downloads
  @Environment(AppModel.self) private var app
  @FocusState private var focused: Bool
  @State private var dropping = false

  var body: some View {
    @Bindable var app = app
    let selected = library.film(app.selection)
    ZStack {
      Backdrop(id: app.selection)
      if library.films.isEmpty && downloads.jobs.isEmpty {
        Welcome()
      } else {
        VStack(alignment: .leading, spacing: 0) {
          Spacer()
          Group {
            if let selected {
              Headline(film: selected).id(selected.id)
            } else if let job = downloads.jobs.first(where: { $0.id == app.selection }) {
              JobHeadline(job: job).id(job.id)
            }
          }
          .padding(.horizontal, Shelf.margin)
          .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 14)), removal: .opacity))
          Shelf().padding(.top, 26)
        }
        .animation(.smooth(duration: 0.45), value: app.selection)
      }
      VStack {
        Spacer()
        if let notice = app.notice {
          Text(notice).font(.callout.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 11)
            .glassEffect(.regular, in: .capsule).padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      if dropping {
        RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.8), style: .init(lineWidth: 3, dash: [10, 8])).padding(14)
      }
    }
    .environment(\.colorScheme, .dark)
    .ignoresSafeArea()
    .contentShape(Rectangle())
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear {
      focused = true
      app.selectSomething()
    }
    .onKeyPress(.leftArrow, phases: [.down, .repeat]) { _ in key { app.move(-1) } }
    .onKeyPress(.rightArrow, phases: [.down, .repeat]) { _ in key { app.move(1) } }
    .onKeyPress(.return) { key { app.playSelection() } }
    .onKeyPress(.space) { key { app.playSelection() } }
    // Back to the arrow keys from the link field and from the player, but never while it plays.
    .onChange(of: app.selection) { if app.player == nil { focused = true } }
    .onChange(of: app.player == nil) { _, browsing in if browsing { focused = true } }
    .overlay(alignment: .top) { TopBar() }  // Outside the key handlers, which must not see typing.
    .onChange(of: library.films.map(\.id) + downloads.jobs.map(\.id)) { app.selectSomething() }
    .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropping) { app.accept($0) }
    .animation(.smooth, value: app.notice)
    .sheet(item: $app.incoming) { ImportSheet(files: $0.files) }
  }
  private func key(_ action: () -> Void) -> KeyPress.Result {
    guard !app.isTyping, app.player == nil else { return .ignored }
    action()
    return .handled
  }
}

// MARK: Backdrop

/// The poster, then after a moment the film itself.
private struct Backdrop: View {
  @Environment(LibraryStore.self) private var library
  @Environment(AppModel.self) private var app
  let id: String?  // a film or a running download
  @State private var preview: URL?
  @State private var live: PlaybackEngine?  // the film itself, when it has no copy yet
  @State private var showing = false
  @State private var playing: String?  // what preview or live belongs to

  var body: some View {
    ZStack {
      Color.black
      if let id {
        Poster(id: id, pixels: 2560, symbol: false).id(id).transition(.opacity)
        if let preview {
          LoopingPreview(file: preview, isScene: preview == library.sceneFile(id)) { withAnimation(.easeInOut(duration: 0.9)) { showing = true } }
            .id(preview).opacity(showing ? 1 : 0)
            .transition(.asymmetric(insertion: .identity, removal: .opacity))
        } else if let live {
          EngineView(engine: live).opacity(showing ? 1 : 0)
        }
      }
      // Keep the lower left readable over any picture.
      LinearGradient(
        stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.55), location: 0.66), .init(color: .black.opacity(0.92), location: 1)],
        startPoint: .top, endPoint: .bottom)
      LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .leading, endPoint: .center)
      LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.18))
    }
    .animation(.easeInOut(duration: 0.55), value: id)
    .task(id: Moment(id: id, browsing: app.isBrowsing, sharp: id.map(library.sharpened.contains) ?? false)) {
      if app.isBrowsing, let id, playing == id, let file = library.backdrop(id) {
        // Something sharper has just been made. Change over without going back to the poster.
        withAnimation(.easeInOut(duration: 0.9)) { preview = file }
        live?.stop()
        live = nil
        return
      }
      endPreview()
      guard app.isBrowsing else { return }
      try? await Task.sleep(for: .seconds(1.1))
      guard !Task.isCancelled, let id else { return }
      if let file = library.backdrop(id) {
        preview = file
        playing = id
      } else if let film = library.film(id), max(film.width, film.height) <= 4096 {
        // 8K would take gigabytes just for browsing.
        await playLive(film)
      }
    }
    .onDisappear(perform: endPreview)
  }
}

extension Backdrop {
  fileprivate struct Moment: Equatable {
    let id: String?
    let browsing: Bool
    let sharp: Bool
  }
  fileprivate func endPreview() {
    showing = false
    playing = nil
    preview = nil
    live?.stop()
    live = nil
  }
  fileprivate func playLive(_ film: Film) async {
    guard let engine = try? await AssetSource.engine(for: library.video(film)) else { return }
    guard !Task.isCancelled, app.isBrowsing else { return engine.stop() }
    live = engine
    playing = film.id
    engine.keepsAwake = false
    engine.isMuted = true
    engine.gravity = .resizeAspectFill
    engine.onFailure = { _ in endPreview() }
    engine.onChange = { [weak engine] in
      if engine?.isBuffering == false, !showing { withAnimation(.easeInOut(duration: 0.9)) { showing = true } }
      if engine?.hasEnded == true { engine?.play() }
    }
    engine.seek(to: film.duration * 0.2, .quick)
    engine.play()
  }
}

// MARK: Headline

private struct Headline: View {
  @Environment(LibraryStore.self) private var library
  @Environment(AppModel.self) private var app
  let film: Film

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if !film.channel.isEmpty {
        Text(film.channel).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
      }
      Text(film.title).font(.system(size: 36, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75)
        .frame(maxWidth: 780, alignment: .leading).shadow(color: .black.opacity(0.4), radius: 14)
      HStack(spacing: 8) {
        ForEach(film.badges, id: \.self) { badge in
          Text(badge).font(.system(size: 11, weight: .bold)).padding(.horizontal, 7).padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.45)))
        }
        Text(PositionBar.clock(film.duration)).monospacedDigit()
        Text(film.bytes.formatted(.byteCount(style: .file)))
      }
      .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.75))
      GlassEffectContainer(spacing: 12) {
        HStack(spacing: 12) {
          Button { app.play(film) } label: {
            Label(film.isStarted ? "继续播放" : "播放", systemImage: "play.fill").font(.system(size: 15, weight: .semibold)).padding(.horizontal, 10).frame(height: 28)
          }
          .buttonStyle(WhitePill())
          if film.isStarted {
            Button { app.play(film, fromStart: true) } label: {
              Image(systemName: "arrow.counterclockwise").font(.system(size: 15, weight: .semibold)).frame(width: 24, height: 28)
            }
            .buttonStyle(.glass).buttonBorderShape(.circle).help("从头播放")
          }
          Menu { FilmMenu(film: film) } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).frame(width: 24, height: 28)
          }
          .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.glass).buttonBorderShape(.circle)
        }
        .controlSize(.large).focusable(false)
      }
      .padding(.top, 4)
    }
    .foregroundStyle(.white)
  }
}

/// The one solid control on the page. System prominent glass turns grey in background windows.
struct WhitePill: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(.black).padding(.horizontal, 12).frame(height: 42)
      .background(.white.opacity(configuration.isPressed ? 0.75 : 1), in: .capsule)
      .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
      .scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.snappy(duration: 0.15), value: configuration.isPressed)
  }
}

private struct FilmMenu: View {
  @Environment(LibraryStore.self) private var library
  @Environment(AppModel.self) private var app
  let film: Film
  var body: some View {
    Button("播放", systemImage: "play") { app.play(film) }
    if film.isStarted { Button("从头播放", systemImage: "arrow.counterclockwise") { app.play(film, fromStart: true) } }
    Divider()
    if let page = film.page {
      Link(destination: page) { Label("打开 YouTube 页面", systemImage: "safari") }
      Button("拷贝链接", systemImage: "link") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(page.absoluteString, forType: .string)
      }
    }
    Button("在访达中显示", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([library.video(film)]) }
    ShareLink(item: library.video(film)) { Label("分享文件…", systemImage: "square.and.arrow.up") }
    Divider()
    Button("移到废纸篓", systemImage: "trash", role: .destructive) { library.remove(film) }
  }
}

private struct JobHeadline: View {
  @Environment(DownloadCenter.self) private var downloads
  let job: DownloadCenter.Job
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(job.channel.isEmpty ? "正在下载" : job.channel).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
      Text(job.title.isEmpty ? "正在读取视频信息…" : job.title).font(.system(size: 36, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75)
        .frame(maxWidth: 780, alignment: .leading)
      Text(status).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.75)).textSelection(.enabled)
      HStack(spacing: 12) {
        if case .failed(let text) = job.state {
          Button("重试", systemImage: "arrow.clockwise") { downloads.retry(job.id) }.buttonStyle(WhitePill())
          if text == YouTube.loginMessage || text == YouTube.botMessage {
            Button("用 Safari 的登录状态重试", systemImage: "safari") { downloads.retry(job.id, safariLogin: true) }.buttonStyle(.glass)
          }
        } else {
          ProgressView(value: job.fraction).frame(width: 260).tint(.white)
        }
        Button("取消下载", systemImage: "xmark") { downloads.cancel(job.id) }.buttonStyle(.glass)
      }
      .controlSize(.large).focusable(false)
    }
    .foregroundStyle(.white)
  }
  private var status: String {
    switch job.state {
    case .waiting: return "等待下载"
    case .reading: return "正在连接 YouTube"
    case .downloading:
      let size = "\(Int64(job.done).formatted(.byteCount(style: .file))) / \(Int64(job.total).formatted(.byteCount(style: .file)))"
      guard job.speed > 0 else { return size }
      let left = Duration.seconds((job.total - job.done) / job.speed).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
      return "\(size)  ·  \(Int64(job.speed).formatted(.byteCount(style: .file)))/秒  ·  还需 \(left)"
    case .merging: return "正在合并画面和声音"
    case .failed(let text): return text
    }
  }
}

// MARK: Shelf

/// A row of cards. The selected one always comes to rest at the left margin, even the last one.
struct Shelf: View {
  static let margin: CGFloat = 52
  static let gap: CGFloat = 22
  static let step = Card.width + gap
  @Environment(LibraryStore.self) private var library
  @Environment(DownloadCenter.self) private var downloads
  @Environment(AppModel.self) private var app
  @State private var position = ScrollPosition()
  @State private var motion = Motion()

  var body: some View {
    let order = app.order
    GeometryReader { area in
      ScrollView(.horizontal) {
        LazyHStack(spacing: Self.gap) {
          // One list: a finished download turns into its film in place.
          ForEach(order, id: \.self) { id in
            let film = library.film(id), job = film == nil ? downloads.jobs.first { $0.id == id } : nil
            Card(id: id, title: film?.title ?? job.map { $0.title.isEmpty ? "正在读取…" : $0.title } ?? "",
              selected: app.selection == id, film: film, job: job)
              .onTapGesture { click(id) }
              .contextMenu { if let film { FilmMenu(film: film) } }
          }
        }
        .padding(.vertical, 22)
        // Not contentMargins: SwiftUI ignores clicks on cards that lie within them.
        .padding(.leading, Self.margin)
        .padding(.trailing, max(Self.margin, area.size.width - Card.width - Self.margin))
      }
      .scrollTargetBehavior(WholeCards())
      // By distance, not by ID: SwiftUI drops a change of ID that comes while the row is still moving.
      .scrollPosition($position)
      .onScrollPhaseChange { _, phase in
        motion.isHeld = phase == .tracking || phase == .interacting
        if motion.isHeld { motion.byHand = true }
        settle()
      }
      .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
        motion.offset = x
        if motion.byHand, order.indices.contains(motion.nearest) { app.select(order[motion.nearest]) }
        settle()
      }
      .onChange(of: Place(id: app.selection, index: order.firstIndex { $0 == app.selection }), initial: true) { old, new in
        guard let i = new.index, !(motion.byHand && i == motion.nearest) else { return }
        motion.byHand = false
        rest(at: i, animated: old.id != new.id)  // A card that only got new neighbors stays where it is.
        settle()
      }
      .scrollIndicators(.never)
      .scrollClipDisabled()
    }
    .frame(height: Card.height + 78)
    .padding(.bottom, 12)
  }
  /// Selects a film, or plays the one that is selected already.
  private func click(_ id: String) {
    // The first click of a double click slides the row, so the second may land on a neighbor. It still means the film
    // that the first one selected, if it did: in a window in the background, the first click only activates.
    var isSecond = false
    if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount > 1 {
      isSecond = event.timestamp - motion.clicked < 2 * NSEvent.doubleClickInterval
    }
    if app.selection == id || isSecond { return app.playSelection() }
    motion.clicked = ProcessInfo.processInfo.systemUptime
    app.select(id)
  }
  private func rest(at index: Int, animated: Bool = true) {
    withAnimation(animated ? .smooth(duration: 0.45) : nil) { position.scrollTo(x: CGFloat(index) * Self.step) }
  }
  /// A key during a swipe, or a wheel that stops between two cards, can leave the row beside the selection. Once
  /// nothing moves any more, put that right.
  private func settle() {
    motion.check?.cancel()
    motion.check = Task {
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, !motion.isHeld else { return }
      motion.byHand = false  // Resizing the window can move the row too, and must not change the selection.
      guard let i = app.order.firstIndex(where: { $0 == app.selection }), abs(motion.offset - CGFloat(i) * Self.step) > 1 else { return }
      rest(at: i)
    }
  }
  /// Where the row is and who moves it. A class, because none of this has to draw the row again.
  @MainActor private final class Motion {
    var offset: CGFloat = 0
    var isHeld = false  // fingers are on it
    var byHand = false  // moving by hand, or still running on from it, so the selection follows
    var clicked: TimeInterval = 0  // when a click last selected a film
    var check: Task<Void, Never>?
    var nearest: Int { Int((offset / Shelf.step).rounded()) }
  }
  private struct Place: Equatable {
    let id: String?
    let index: Int?
  }
  private struct WholeCards: ScrollTargetBehavior {
    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
      target.rect.origin.x = (target.rect.minX / Shelf.step).rounded() * Shelf.step
    }
  }
}

private struct Card: View {
  static let width: CGFloat = 248
  static let height: CGFloat = 139.5
  let id: String
  let title: String
  let selected: Bool
  var film: Film?
  var job: DownloadCenter.Job?
  @State private var pointer: CGPoint?

  var body: some View {
    let tilt = pointer.map { CGSize(width: $0.x / Self.width - 0.5, height: $0.y / Self.height - 0.5) } ?? .zero
    VStack(alignment: .leading, spacing: 12) {
      Poster(id: id, pixels: 640)
        .frame(width: Self.width, height: Self.height)
        .overlay { if let job { progress(job) } }
        .overlay(alignment: .bottom) { if let film, film.isStarted { watched(film.position / film.duration) } }
        .overlay {  // A soft light that follows the pointer across the glass.
          if let pointer {
            RadialGradient(colors: [.white.opacity(0.32), .clear], center: .init(x: pointer.x / Self.width, y: pointer.y / Self.height), startRadius: 0, endRadius: 190)
              .blendMode(.plusLighter)
          }
        }
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(LinearGradient(colors: [.white.opacity(selected ? 0.9 : 0.28), .white.opacity(selected ? 0.35 : 0.06)], startPoint: .top, endPoint: .bottom), lineWidth: selected ? 2 : 1)
        }
        .shadow(color: .black.opacity(selected ? 0.6 : 0.35), radius: selected ? 24 : 10, y: selected ? 14 : 6)
        .rotation3DEffect(.degrees(tilt.width * 11), axis: (0, 1, 0), perspective: 0.5)
        .rotation3DEffect(.degrees(-tilt.height * 11), axis: (1, 0, 0), perspective: 0.5)
        .scaleEffect(selected ? 1.06 : pointer != nil ? 1.03 : 0.96)
      Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).foregroundStyle(.white.opacity(selected ? 0.95 : 0.55))
        .frame(width: Self.width, alignment: .leading)
    }
    .contentShape(Rectangle())
    .onContinuousHover { phase in
      withAnimation(.interactiveSpring(duration: 0.25)) {
        if case .active(let point) = phase, point.y <= Self.height { pointer = point } else { pointer = nil }
      }
    }
    .animation(.spring(duration: 0.42, bounce: 0.22), value: selected)
    .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isButton)
  }

  private func watched(_ part: Double) -> some View {
    GeometryReader { area in
      Capsule().fill(.white.opacity(0.35)).overlay(alignment: .leading) { Capsule().fill(.white).frame(width: area.size.width * part) }
    }
    .frame(height: 4).padding(10)
  }
  private func progress(_ job: DownloadCenter.Job) -> some View {
    ZStack {
      Color.black.opacity(0.45)
      if case .failed = job.state {
        Image(systemName: "exclamationmark.arrow.circlepath").font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
      } else if job.state == .downloading {
        ZStack {
          Circle().stroke(.white.opacity(0.22), lineWidth: 4)
          Circle().trim(from: 0, to: job.fraction).stroke(.white, style: .init(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
          Text("\(Int(job.fraction * 100))").font(.system(size: 14, weight: .bold)).monospacedDigit()
        }
        .frame(width: 48, height: 48).foregroundStyle(.white)
      } else {
        ProgressView().tint(.white)
      }
    }
  }
}

// MARK: Top bar and empty state

/// One glass field that takes a link and starts the download.
struct LinkField: View {
  @Environment(AppModel.self) private var app
  @State private var text = ""
  @FocusState private var editing: Bool
  var wide = false

  var body: some View {
    @Bindable var app = app
    HStack(spacing: 10) {
      Image(systemName: "link").foregroundStyle(.white.opacity(0.6))
      TextField("粘贴 YouTube 链接", text: $text, prompt: Text("粘贴 YouTube 链接").foregroundStyle(.white.opacity(0.6))).textFieldStyle(.plain).focused($editing)
        .onSubmit(submit)
        .onChange(of: editing) { app.isTyping = editing }
        .onDisappear { app.isTyping = false }
        .onExitCommand { editing = false }
        .onChange(of: text) { old, new in
          // A whole link pasted at once needs no further confirmation.
          if new.count - old.count > 10, YouTube.videoID(in: new) != nil { submit() }
        }
      Picker("画质", selection: $app.quality) {
        ForEach(YouTube.Quality.allCases) { Text($0.rawValue).tag($0) }
      }
      .labelsHidden().buttonStyle(.borderless).fixedSize().help("新下载的画质")
      Button(action: submit) { Image(systemName: "arrow.down.circle.fill").font(.system(size: 20)) }
        .buttonStyle(.plain).disabled(text.isEmpty).opacity(text.isEmpty ? 0.35 : 1).help("下载到片库")
    }
    .font(.system(size: 14)).foregroundStyle(.white)
    .padding(.horizontal, 16).frame(width: wide ? 520 : 400, height: 42)
    .glassEffect(.regular.tint(.black.opacity(0.42)).interactive(), in: .capsule)
  }
  private func submit() {
    guard !text.isEmpty else { return }
    if app.download(text) { text = ""; editing = false }
  }
}

private struct TopBar: View {
  @Environment(LibraryStore.self) private var library
  @Environment(DownloadCenter.self) private var downloads
  @Environment(AppModel.self) private var app
  var body: some View {
    HStack {
      Spacer()
      if !(library.films.isEmpty && downloads.jobs.isEmpty) {
        LinkField()
        Button { app.chooseFiles() } label: { Image(systemName: "plus").font(.system(size: 15, weight: .semibold)).frame(width: 22, height: 26) }
          .buttonStyle(.glass(.regular.tint(.black.opacity(0.42)))).buttonBorderShape(.circle).controlSize(.large).help("加入本地视频 (⌘O)")
      }
    }
    .focusable(false)
    .padding(.top, 20).padding(.trailing, 24)
  }
}

private struct Welcome: View {
  @Environment(AppModel.self) private var app
  var body: some View {
    ZStack {
      // A quiet stage light instead of an empty black window.
      RadialGradient(colors: [Color(red: 0.42, green: 0.27, blue: 0.16).opacity(0.7), .clear], center: .init(x: 0.5, y: 1.15), startRadius: 20, endRadius: 760)
      VStack(spacing: 22) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
        Text("你的片库还是空的").font(.system(size: 30, weight: .bold))
        Text("粘贴一个 YouTube 链接，视频会以最高画质直接存进这里。").font(.system(size: 15)).foregroundStyle(.white.opacity(0.7))
        if YouTube.isReady {
          LinkField(wide: true).padding(.top, 8)
        } else {
          VStack(spacing: 8) {
            Text("下载功能需要 yt-dlp 和 ffmpeg，请先在终端运行：")
            Text("brew install yt-dlp ffmpeg").font(.system(.body, design: .monospaced)).textSelection(.enabled)
              .padding(.horizontal, 14).padding(.vertical, 8).glassEffect(.regular, in: .rect(cornerRadius: 12))
          }
        }
        Button("加入电脑上已有的视频…") { app.chooseFiles() }.buttonStyle(.glass).controlSize(.large)
      }
      .foregroundStyle(.white).focusable(false)
    }
  }
}

private struct ImportSheet: View {
  @Environment(LibraryStore.self) private var library
  @Environment(DownloadCenter.self) private var downloads
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  let files: [URL]
  @State private var working = false
  @State private var problems: [String] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("把 \(files.count) 个视频加入片库").font(.title2.weight(.semibold))
      Text("移入后，原来的位置不再保留文件，以后都在这里看。拷贝会保留原文件，在同一块磁盘上几乎不占额外空间。")
        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if !problems.isEmpty { Text(problems.joined(separator: "\n")).foregroundStyle(.orange).font(.callout).textSelection(.enabled) }
      HStack {
        Button(problems.isEmpty ? "取消" : "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        if working { ProgressView().controlSize(.small) }
        if problems.isEmpty {
          Button("拷贝") { bringIn(move: false) }
          Button("移入片库") { bringIn(move: true) }.keyboardShortcut(.defaultAction)
        }
      }
      .disabled(working).padding(.top, 6)
    }
    .padding(24).frame(width: 440)
  }
  private func bringIn(move: Bool) {
    working = true
    let known = Set(library.films.map(\.id))
    Task {
      problems = await library.bringIn(files, move: move)
      working = false
      downloads.completeArtwork()
      if let new = library.films.first(where: { !known.contains($0.id) }) { app.select(new.id) }
      if problems.isEmpty { dismiss() }
    }
  }
}
