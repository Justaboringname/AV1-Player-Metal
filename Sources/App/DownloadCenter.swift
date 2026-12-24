import Foundation
import Observation

/// Downloads one film at a time straight into the library.
@MainActor @Observable
final class DownloadCenter {
  struct Job: Identifiable, Codable {
    let id: String
    var quality: String
    var title = ""
    var channel = ""
    var added = Date()
    // Not saved.
    var state = State.waiting
    var done = 0.0
    var total = 0.0
    var speed = 0.0
    enum State: Equatable { case waiting, reading, downloading, merging, failed(String) }
    enum CodingKeys: String, CodingKey { case id, quality, title, channel, added }
    var fraction: Double { total > 0 ? min(1, done / total) : 0 }
  }
  private(set) var jobs: [Job] = []
  private let library: LibraryStore
  private var running: (id: String, task: Task<Void, Never>)?
  private var ending: [String: Task<Void, Never>] = [:]  // cancelled, by film
  private var artwork: Task<Void, Never>?

  init(library: LibraryStore) {
    self.library = library
    // Unfinished downloads from the last session go on where they stopped.
    let folders = (try? FileManager.default.contentsOfDirectory(at: library.root, includingPropertiesForKeys: nil)) ?? []
    for folder in folders where library.film(folder.lastPathComponent) == nil {
      if let data = try? Data(contentsOf: folder.appending(path: "job.json")),
        let job = try? JSONDecoder().decode(Job.self, from: data), job.id == folder.lastPathComponent
      {
        jobs.append(job)
      }
    }
    jobs.sort { $0.added < $1.added }
    next()
    completeArtwork()
  }

  enum Answer { case started, running(String), arriving, alreadyHere(String), notYouTube }
  /// The link of a download that failed starts it again, in the quality asked for now.
  func add(_ text: String, quality: YouTube.Quality) -> Answer {
    guard let id = YouTube.videoID(in: text) else { return .notYouTube }
    if library.film(id) != nil { return .alreadyHere(id) }
    // Both would use the same folder, and cancelling the download would delete the film in it.
    if library.arriving.contains(id) { return .arriving }
    if let job = jobs.first(where: { $0.id == id }) {
      guard case .failed = job.state else { return .running(id) }
      if job.quality == quality.rawValue {
        retry(id)
        return .started
      }
      cancel(id)
    }
    let job = Job(id: id, quality: quality.rawValue)
    jobs.append(job)
    remember(job)
    next()
    return .started
  }
  func cancel(_ id: String) {
    if running?.id == id {
      running?.task.cancel()
      ending[id] = running?.task
      running = nil
    }
    useSafariLogin.remove(id)
    jobs.removeAll { $0.id == id }
    discard(id)
    next()
  }
  /// Deletes an unfinished download, but never a film that is already there.
  private func discard(_ id: String) {
    let folder = library.folder(id), files = FileManager.default
    if library.film(id) == nil && !files.fileExists(atPath: folder.appending(path: "film.json").path) {
      try? files.removeItem(at: folder)
      return
    }
    for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    where file.lastPathComponent.hasPrefix("part-") || file.lastPathComponent == "job.json" {
      try? files.removeItem(at: file)
    }
  }
  /// Quitting: end yt-dlp but keep its partial files for the next launch.
  func suspend() {
    running?.task.cancel()
    if let id = running?.id { LoginHelper.discard(id) }  // The task will not get to it any more.
    artwork?.cancel()
  }
  func retry(_ id: String, safariLogin: Bool = false) {
    change(id) { $0.state = .waiting }
    if safariLogin { useSafariLogin.insert(id) }
    next()
  }
  private var useSafariLogin: Set<String> = []

  private func change(_ id: String, _ edit: (inout Job) -> Void) {
    if let i = jobs.firstIndex(where: { $0.id == id }) { edit(&jobs[i]) }
  }
  private func remember(_ job: Job) {
    let folder = library.folder(job.id)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? JSONEncoder().encode(job).write(to: folder.appending(path: "job.json"), options: .atomic)
  }

  private func next() {
    guard running == nil, let job = jobs.first(where: { $0.state == .waiting }) else { return }
    change(job.id) { $0.state = .reading }
    let previous = ending.removeValue(forKey: job.id)
    let task = Task {
      do {
        // The same film was cancelled a moment ago. That task still deletes the login, which both share.
        await previous?.value
        try Task.checkCancellation()
        try await download(job)
        useSafariLogin.remove(job.id)
        jobs.removeAll { $0.id == job.id }
      } catch {
        if Task.isCancelled { return }  // cancel() has cleaned up.
        change(job.id) { $0.state = .failed(error.localizedDescription) }
      }
      running = nil
      next()
      completeArtwork()
    }
    running = (job.id, task)
  }

  private func download(_ job: Job) async throws {
    let id = job.id, folder = library.folder(id)
    let files = Box<[URL]>()
    let meter = Meter()
    async let artwork: Void = fetchArtwork(id)
    // Read right before use, and delete in every case: the file holds the user's login.
    let cookies = await LoginHelper.cookies(for: id)
    defer { LoginHelper.discard(id) }
    try Task.checkCancellation()
    let arguments = YouTube.film(
      id, quality: YouTube.Quality(rawValue: job.quality) ?? .best, to: folder, cookies: cookies,
      safariLogin: useSafariLogin.contains(id))
    do {
      try await YouTube.run(arguments) { [weak self] event in
        if case .file(let url) = event {
          files.value = (files.value ?? []) + [url]
          if !Self.isMerged(url), files.value?.count == 1 {
            DispatchQueue.main.async { self?.previewArrived(url, for: id) }
          }
        }
        guard meter.isDue(event) else { return }
        DispatchQueue.main.async { self?.apply(event, to: id) }
      }
    } catch {
      // yt-dlp reports failure even when only the optional preview could not be fetched.
      guard !Task.isCancelled, let last = files.value?.last, Self.isMerged(last) else {
        let refused = [YouTube.botMessage, YouTube.loginMessage].contains(error.localizedDescription)
        throw refused && cookies != nil ? MediaError(YouTube.expiredMessage) : error
      }
    }
    await artwork
    // The film is the last file. Give it its final name.
    let parts = files.value ?? []
    guard let part = parts.last else { throw MediaError("没有找到下载好的文件。") }
    guard library.film(id) == nil else { throw MediaError("片库里已经有这个视频。") }
    let file = folder.appending(path: "video." + part.pathExtension)
    try? FileManager.default.removeItem(at: file)
    try FileManager.default.moveItem(at: part, to: file)
    // A lone file was the film, so what previewArrived() copied is not a preview.
    if parts.count == 1 { try? FileManager.default.removeItem(at: library.previewFile(id)) }
    for extra in parts.dropLast() {
      if FileManager.default.fileExists(atPath: library.previewFile(id).path) {
        try? FileManager.default.removeItem(at: extra)
      } else {
        try? FileManager.default.moveItem(at: extra, to: library.previewFile(id))
      }
    }
    var film = Film(id: id, title: jobs.first { $0.id == id }?.title ?? id)
    film.channel = jobs.first { $0.id == id }?.channel ?? ""
    film.page = YouTube.page(id)
    film.videoFile = file.lastPathComponent
    try await MediaFacts.read(file).apply(to: &film)
    try Task.checkCancellation()  // cancel() has deleted the file.
    try? FileManager.default.removeItem(at: folder.appending(path: "job.json"))
    library.add(film)
    discard(id)  // Only parts are left, such as those of a format that an earlier version asked for.
    scenesTried.remove(id)
    announce(film)
  }

  /// Replaced by the tests, which must not send notifications.
  var announce: (Film) -> Void = DownloadCenter.notify
  private static func notify(_ film: Film) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = [
      "-e", "on run argv", "-e", "display notification (item 1 of argv) with title (item 2 of argv)", "-e", "end run",
      film.title, "下载完成（\(film.badges.joined(separator: " "))）",
    ]
    try? process.run()
  }

  /// Picture and sound joined into one file: "part-<video>+<audio>.mp4".
  private nonisolated static func isMerged(_ file: URL) -> Bool { file.lastPathComponent.contains("+") }

  /// With two files, the first one is the preview. A lone file is the film itself.
  private func previewArrived(_ file: URL, for id: String) {
    let folder = library.folder(id)
    Task {
      try? await Task.sleep(for: .seconds(1))
      guard jobs.contains(where: { $0.id == id }), FileManager.default.fileExists(atPath: file.path) else { return }
      // Copy, because yt-dlp looks for its own file name when a download is resumed.
      if (try? FileManager.default.copyItem(at: file, to: folder.appending(path: "preview.mp4"))) != nil { library.didSharpen(id) }
    }
  }

  private func apply(_ event: YouTube.Event, to id: String) {
    change(id) { job in
      switch event {
      case .details(let details):
        job.title = details.title ?? job.title
        job.channel = details.channel ?? job.channel
        remember(job)
      case .progress(let done, let total, let speed):
        // Preview, picture and sound arrive one after another. The picture is by far the largest,
        // so the bar follows the largest part and never runs backwards.
        if total >= job.total {
          job.state = .downloading
          (job.done, job.total, job.speed) = (done, total, speed)
        } else if job.done >= job.total {
          job.state = .merging
        }
      case .file: (job.done, job.total, job.speed) = (0, 0, 0)  // Measure the next one afresh.
      }
    }
  }

  private func fetchArtwork(_ id: String) async {
    async let details = YouTube.details(id)
    // Without a channel the film was never looked up, and its poster is only a frame of the film.
    let lookedUp = library.film(id).map { !$0.channel.isEmpty } ?? false
    if !lookedUp || !FileManager.default.fileExists(atPath: library.poster(id).path) {
      _ = await YouTube.poster(id, to: library.poster(id))
    }
    guard let found = await details else { return }
    change(id) {
      $0.title = found.title ?? $0.title
      $0.channel = found.channel ?? $0.channel
    }
    if library.film(id) != nil {
      library.update(id) {
        $0.title = found.title ?? $0.title
        $0.channel = found.channel ?? $0.channel
      }
    }
  }

  /// Adds what films still lack, one at a time. Scenes and previews wait while a film plays or
  /// downloads, because both need the processor and the memory more.
  func completeArtwork() {
    guard artwork == nil else { return }
    artwork = Task {
      defer { artwork = nil }
      while !Task.isCancelled {
        if let film = library.films.first(where: { needsPoster($0) }) {
          postersTried.insert(film.id)
          await fetchArtwork(film.id)
        } else if let film = library.films.first(where: { needsScene($0) || needsPreview($0) }) {
          // The scene first: it takes less time, and the backdrop is the larger picture.
          let scene = needsScene(film)
          if isBusy {
            try? await Task.sleep(for: .seconds(5))
          } else if await makeCopy(of: film, scene: scene) {
            // Remember failures only. The same film may be deleted and downloaded again.
            if scene, needsScene(film) { scenesTried.insert(film.id) }
            if !scene, needsPreview(film) { previewsTried.insert(film.id) }
          }
        } else {
          return
        }
      }
    }
  }
  /// Set by the app: a film is playing.
  var isPlaying: () -> Bool = { false }
  private var isBusy: Bool { running != nil || isPlaying() }

  /// Returns false when it had to give way and should be tried again later.
  private func makeCopy(of film: Film, scene: Bool) async -> Bool {
    let source = library.video(film), target = scene ? library.sceneFile(film.id) : library.previewFile(film.id)
    let work = Task {
      if scene {
        try await PreviewMaker.scene(of: film, from: source, to: target)
        library.didSharpen(film.id)
      } else {
        try await PreviewMaker.preview(of: film, from: source, to: target)
      }
    }
    let watch = Task {
      while !Task.isCancelled {
        if isBusy || library.film(film.id) == nil { return work.cancel() }
        try? await Task.sleep(for: .seconds(1))
      }
    }
    defer { watch.cancel() }
    return await withTaskCancellationHandler {
      if case .failure(let error) = await work.result { return !(error is CancellationError) }
      return true
    } onCancel: {
      work.cancel()
    }
  }
  private var postersTried: Set<String> = []
  private var scenesTried: Set<String> = []
  private var previewsTried: Set<String> = []
  private func needsPoster(_ film: Film) -> Bool {
    film.page != nil && !postersTried.contains(film.id)
      && (film.channel.isEmpty || !FileManager.default.fileExists(atPath: library.poster(film.id).path))
  }
  /// Only for films that are sharper than 720p, the size of the copies made here and of older downloads.
  private func needsScene(_ film: Film) -> Bool {
    !scenesTried.contains(film.id) && !film.isLight && max(film.width, film.height) > 1280
      && !FileManager.default.fileExists(atPath: library.sceneFile(film.id).path)
  }
  private func needsPreview(_ film: Film) -> Bool {
    !previewsTried.contains(film.id) && library.preview(film.id) == nil
  }
}

/// Progress lines arrive many times a second; the interface needs a few.
private final class Meter: @unchecked Sendable {
  private var last = Date.distantPast
  func isDue(_ event: YouTube.Event) -> Bool {
    guard case .progress(let done, let total, _) = event, done < total else { return true }
    if Date().timeIntervalSince(last) < 0.2 { return false }
    last = Date()
    return true
  }
}
final class Box<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value?
  var value: Value? {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}
