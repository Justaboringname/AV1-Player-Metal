import AVFoundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VideoToolbox

/// What the window shows, and the actions menus and views share.
@MainActor @Observable
final class AppModel {
  static let shared = AppModel()
  let library: LibraryStore
  let downloads: DownloadCenter
  var player: PlayerModel?
  private(set) var selection: String?
  /// Follows the scroll view, which reports the card at its leading edge.
  var scrolled: String? {
    didSet { if let scrolled, scrolled != selection { selection = scrolled } }
  }
  /// The link field has the keyboard.
  var isTyping = false
  /// Previews run only while somebody can see them.
  var isBrowsing: Bool { player == nil && windowIsVisible && appIsActive }
  private var windowIsVisible = false
  private var appIsActive = false
  private(set) var notice: String?
  struct Incoming: Identifiable {
    let id = UUID()
    let files: [URL]
  }
  var incoming: Incoming?
  var quality = YouTube.Quality(rawValue: UserDefaults.standard.string(forKey: "quality") ?? "") ?? .best {
    didSet { UserDefaults.standard.set(quality.rawValue, forKey: "quality") }
  }

  private init() {
    library = LibraryStore()
    downloads = DownloadCenter(library: library)
    if library.recovered { say("片库索引损坏，已从各个文件夹里恢复") }
    downloads.isPlaying = { [weak self] in self?.player != nil }
    NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
    ) { note in
      MainActor.assumeIsolated {
        guard let window = note.object as? NSWindow, window.identifier?.rawValue.hasPrefix("main") == true else { return }
        let visible = window.occlusionState.contains(.visible)
        if AppModel.shared.windowIsVisible != visible { AppModel.shared.windowIsVisible = visible }
      }
    }
    for (name, active) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { AppModel.shared.appIsActive = active }
      }
    }
  }

  // MARK: Selection

  /// Cards from left to right: running downloads, then films from new to old.
  var order: [String] {
    downloads.jobs.map(\.id).filter { library.film($0) == nil } + library.films.map(\.id)
  }
  func select(_ id: String) {
    selection = id
    withAnimation(.smooth(duration: 0.45)) { scrolled = id }
  }
  func move(_ step: Int) {
    guard let i = order.firstIndex(where: { $0 == selection }) else { return selectSomething() }
    let next = i + step
    if order.indices.contains(next) { select(order[next]) }
  }
  /// Keeps the selection valid when films come and go.
  func selectSomething() {
    if let selection, order.contains(selection) { return }
    if let first = order.first { select(first) } else { selection = nil }
  }

  // MARK: Playback

  func play(_ film: Film, fromStart: Bool = false) {
    player?.close()
    select(film.id)
    withAnimation(.easeInOut(duration: 0.35)) { player = PlayerModel(library: library, film: film, fromStart: fromStart) }
  }
  func playSelection() {
    if let film = library.film(selection) { play(film) }
  }
  func open(_ file: URL) {
    player?.close()
    player = PlayerModel(library: library, file: file)
  }
  func closePlayer() {
    player?.close()
    withAnimation(.easeInOut(duration: 0.3)) { player = nil }
  }
  var following: Film? {
    guard let i = library.films.firstIndex(where: { $0.id == player?.filmID }), i + 1 < library.films.count else { return nil }
    return library.films[i + 1]
  }

  // MARK: Adding

  @discardableResult
  func download(_ text: String) -> Bool {
    guard YouTube.isReady else {
      say("需要先安装 yt-dlp 和 ffmpeg：brew install yt-dlp ffmpeg")
      return false
    }
    switch downloads.add(text, quality: quality) {
    case .started:
      if let id = YouTube.videoID(in: text) { select(id) }
      return true
    case .running(let id):
      select(id)
      say("这个视频正在下载")
      return true
    case .arriving:
      say("这个视频正在加入片库")
      return true
    case .alreadyHere(let id):
      select(id)
      say("这个视频已经在片库里了")
      return true
    case .notYouTube:
      say("这不是 YouTube 视频链接")
      return false
    }
  }
  static let videoTypes: [UTType] = [.mpeg4Movie, .quickTimeMovie, UTType("com.apple.m4v-video") ?? .movie]
  func chooseFiles() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    panel.allowedContentTypes = Self.videoTypes
    panel.message = "选择视频，或选择装有视频的文件夹"
    panel.prompt = "加入"
    guard panel.runModal() == .OK else { return }
    offer(panel.urls)
  }
  /// Expands folders one level deep and asks how to bring the files in.
  func offer(_ urls: [URL]) {
    let extensions: Set = ["mp4", "m4v", "mov"]
    let files = urls.flatMap { url -> [URL] in
      guard url.hasDirectoryPath else { return [url] }
      return (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }.filter { extensions.contains($0.pathExtension.lowercased()) }
    if files.isEmpty { say("没有找到 MP4、MOV 或 M4V 视频") } else { incoming = Incoming(files: files.sorted { $0.path < $1.path }) }
  }
  func accept(_ providers: [NSItemProvider]) -> Bool {
    Task {
      var files = [URL]()
      for provider in providers {
        if let url = await provider.link {
          if url.isFileURL { files.append(url) } else { download(url.absoluteString) }
        }
      }
      if !files.isEmpty { offer(files) }
    }
    return !providers.isEmpty
  }

  private var noticeTask: Task<Void, Never>?
  func say(_ text: String) {
    notice = text
    noticeTask?.cancel()
    noticeTask = Task {
      try? await Task.sleep(for: .seconds(3.5))
      if !Task.isCancelled { notice = nil }
    }
  }
}

extension NSItemProvider {
  /// A file or web address, also when a browser offers it as plain text.
  @MainActor var link: URL? {
    get async {
      await withCheckedContinuation { done in
        if canLoadObject(ofClass: URL.self) {
          _ = loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url) }
        } else {
          _ = loadObject(ofClass: String.self) { text, _ in
            done.resume(returning: text.flatMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) })
          }
        }
      }
    }
  }
}

@main
struct AV1PlayerApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
  private let app = AppModel.shared

  var body: some Scene {
    Window("AV1 Player", id: "main") {
      ZStack {
        HomeView().opacity(app.player == nil ? 1 : 0).allowsHitTesting(app.player == nil)
        if let player = app.player {
          PlayerView(
            model: player, close: { app.closePlayer() },
            next: app.following.map { film in { app.play(film) } }
          )
          .id(ObjectIdentifier(player))
          .transition(.opacity)
        }
      }
      .frame(minWidth: 860, minHeight: 540)
      .onDisappear { app.closePlayer() }  // A closed window must not keep playing.
      .environment(app).environment(app.library).environment(app.downloads)
      .preferredColorScheme(.dark)
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1280, height: 760)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("粘贴链接并下载") {
          if let text = NSPasteboard.general.string(forType: .string) { app.download(text) }
        }
        .keyboardShortcut("v", modifiers: [.command, .shift])
        Button("加入本地视频…") { app.chooseFiles() }.keyboardShortcut("o")
        Divider()
        Button("返回片库") { app.closePlayer() }.keyboardShortcut("1").disabled(app.player == nil)
      }
    }
  }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationWillFinishLaunching(_ notification: Notification) {
    for codec in [kCMVideoCodecType_AV1, kCMVideoCodecType_VP9] { VTRegisterSupplementalVideoDecoderIfAvailable(codec) }
    NSApp.appearance = NSAppearance(named: .darkAqua)
    NSApp.servicesProvider = self
  }
  /// Finder's "Open With" plays at once and leaves the file where it is.
  func application(_ application: NSApplication, open urls: [URL]) {
    if let file = urls.first(where: \.isFileURL) { return AppModel.shared.open(file) }
    // The Safari service hands over the address of the page. Stay in the background.
    for url in urls { AppModel.shared.download(url.absoluteString) }
  }
  /// The Services menu entry for links and selected text in any app.
  @objc func downloadFromService(_ board: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
    let text = board.string(forType: .URL) ?? board.string(forType: .string) ?? ""
    NSApp.activate()
    AppModel.shared.download(text)
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { AppModel.shared.downloads.jobs.isEmpty }
  func applicationWillTerminate(_ notification: Notification) {
    AppModel.shared.player?.close()
    AppModel.shared.downloads.suspend()
    AppModel.shared.library.saveNow()
  }
}
