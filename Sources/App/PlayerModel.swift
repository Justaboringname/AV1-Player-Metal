import AppKit
import AVFoundation
import Observation

/// The film on screen. Views call this; it alone talks to the engine.
@MainActor @Observable
final class PlayerModel {
  let title: String
  let subtitle: String
  let filmID: String?
  private(set) var engine: PlaybackEngine?
  private(set) var isPlaying = false
  private(set) var isBuffering = true
  private(set) var hasEnded = false
  private(set) var failure: String?
  private(set) var duration = 0.0
  let scrub: ScrubImages
  var fills = false { didSet { engine?.gravity = fills ? .resizeAspectFill : .resizeAspect } }

  private let library: LibraryStore
  private var opening: Task<Void, Never>?
  private var saver: Timer?
  private static var lastSpeed: Float = 1

  init(library: LibraryStore, film: Film, fromStart: Bool) {
    self.library = library
    title = film.title
    subtitle = ([film.channel].filter { !$0.isEmpty } + film.badges).joined(separator: "  ·  ")
    filmID = film.id
    scrub = ScrubImages(preview: library.preview(film.id))
    open(library.video(film), at: film.isStarted && !fromStart ? film.position : 0)
  }
  init(library: LibraryStore, file: URL) {
    self.library = library
    title = file.deletingPathExtension().lastPathComponent
    subtitle = ""
    filmID = nil
    scrub = ScrubImages(preview: nil)
    open(file, at: 0)
  }

  private func open(_ file: URL, at time: Double) {
    opening = Task { [self] in
      do {
        let engine = try await AssetSource.engine(for: file)
        guard !Task.isCancelled else { return engine.stop() }
        self.engine = engine
        duration = engine.duration
        let settings = UserDefaults.standard
        engine.volume = settings.object(forKey: "volume") as? Float ?? 1
        engine.isMuted = settings.bool(forKey: "muted")
        engine.rate = Self.lastSpeed
        engine.gravity = fills ? .resizeAspectFill : .resizeAspect
        engine.onChange = { [weak self] in self?.refresh() }
        engine.onFailure = { [weak self] in self?.fail($0) }
        if time > 0 { engine.seek(to: time, .exact) }
        engine.play()
        refresh()
        if let filmID {
          library.update(filmID) { $0.lastPlayed = Date() }
          saver = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.savePosition() }
          }
        }
      } catch {
        if !Task.isCancelled { fail(error.localizedDescription) }
      }
    }
  }
  func close() {
    savePosition()
    opening?.cancel()
    saver?.invalidate()
    engine?.stop()
    engine = nil
  }
  private func fail(_ message: String) {
    savePosition()
    engine?.stop()
    engine = nil
    isBuffering = false
    isPlaying = false
    failure = message
  }
  private func refresh() {
    guard let engine else { return }
    if isPlaying != engine.wantsPlay { isPlaying = engine.wantsPlay }
    if isBuffering != engine.isBuffering { isBuffering = engine.isBuffering }
    if hasEnded != engine.hasEnded { hasEnded = engine.hasEnded }
  }
  private func savePosition() {
    guard let filmID, let engine, !engine.isBuffering else { return }
    let time = engine.hasEnded ? 0 : engine.currentTime
    library.update(filmID) { $0.position = time }
  }

  // MARK: Commands

  var time: Double { engine?.currentTime ?? 0 }
  func togglePlay() {
    guard let engine else { return }
    engine.wantsPlay ? engine.pause() : engine.play()
  }
  func skip(_ seconds: Double) { engine?.seek(to: time + seconds, .step) }
  func seek(_ time: Double) { engine?.seek(to: time, .quick) }

  var volume: Float {
    get { access(keyPath: \.volume); return engine?.isMuted == true ? 0 : engine?.volume ?? 1 }
    set {
      withMutation(keyPath: \.volume) {
        engine?.volume = newValue
        engine?.isMuted = newValue == 0
      }
      UserDefaults.standard.set(newValue, forKey: "volume")
      UserDefaults.standard.set(newValue == 0, forKey: "muted")
    }
  }
  func toggleMute() {
    withMutation(keyPath: \.volume) {
      guard let engine else { return }
      if engine.volume == 0 {
        // Turned all the way down. The next film starts with what is saved, so save this too.
        (engine.volume, engine.isMuted) = (0.5, false)
        UserDefaults.standard.set(engine.volume, forKey: "volume")
      } else {
        engine.isMuted.toggle()
      }
      UserDefaults.standard.set(engine.isMuted, forKey: "muted")
    }
  }
  var speed: Float {
    get { access(keyPath: \.speed); return engine?.rate ?? Self.lastSpeed }
    set {
      withMutation(keyPath: \.speed) { engine?.rate = newValue }
      Self.lastSpeed = newValue
    }
  }
}
