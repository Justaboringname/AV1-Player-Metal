import AppKit
import AVFoundation
import Observation

/// One film. Its files live in `Library/<id>/`, which the app owns.
struct Film: Codable, Identifiable, Hashable {
  let id: String
  var title: String
  var channel = ""
  var page: URL?
  var added = Date()
  var duration = 0.0
  var width = 0
  var height = 0
  var frameRate = 0.0
  var dynamicRange = "SDR"
  var codec = ""
  var bytes: Int64 = 0
  var position = 0.0
  var lastPlayed: Date?
  var videoFile = "video.mp4"

  /// Card and hero line: "8K · HDR · 60 帧 · 3:29".
  var badges: [String] {
    var result = [String]()
    switch max(width, height) {
    case 7000...: result.append("8K")
    case 3800...: result.append("4K")
    case 2500...: result.append("1440p")
    case 1...: result.append("\(min(width, height))p")
    default: break
    }
    if dynamicRange != "SDR" { result.append(dynamicRange) }
    if frameRate > 31 { result.append("\(Int(frameRate.rounded())) 帧") }
    return result
  }
  var isStarted: Bool { position > 5 && position < duration - 10 }
}

@MainActor @Observable
final class LibraryStore {
  private(set) var films: [Film] = []
  /// Set when the index could not be read and films were found by looking at their folders.
  private(set) var recovered = false
  let root: URL
  private var saving = false
  private var changed: Set<String> = []  // films whose own record is out of date

  init() {
    let override = ProcessInfo.processInfo.environment["AV1_LIBRARY_DIR"].map { URL(fileURLWithPath: $0) }
    root = override ?? URL.applicationSupportDirectory.appending(path: "AV1 Player/Library")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let data = try? Data(contentsOf: index) {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      do {
        films = try decoder.decode([Film].self, from: data)
      } catch {
        // Keep an unreadable index for recovery instead of overwriting it.
        try? FileManager.default.copyItem(at: index, to: root.appending(path: "library-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
        recovered = true
      }
    }
    adoptFolders()
  }

  /// Every film also describes itself in its folder. That brings back films that were put back from
  /// the Trash, or that the index lost.
  private func adoptFolders() {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let known = Set(films.map(\.id))
    let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    let found = folders.compactMap { folder -> Film? in
      guard !known.contains(folder.lastPathComponent), let data = try? Data(contentsOf: record(folder.lastPathComponent)),
        let film = try? decoder.decode(Film.self, from: data), film.id == folder.lastPathComponent,
        FileManager.default.fileExists(atPath: video(film).path)
      else { return nil }
      return film
    }
    if !found.isEmpty { films = (films + found).sorted { $0.added > $1.added } }
    changed = Set(films.map(\.id).filter { !FileManager.default.fileExists(atPath: record($0).path) })
    if !found.isEmpty || !changed.isEmpty { save() }
  }

  private var index: URL { root.appending(path: "library.json") }
  private func record(_ id: String) -> URL { folder(id).appending(path: "film.json") }
  func folder(_ id: String) -> URL { root.appending(path: id) }
  func video(_ film: Film) -> URL { folder(film.id).appending(path: film.videoFile) }
  func poster(_ id: String) -> URL { folder(id).appending(path: "poster.jpg") }
  func previewFile(_ id: String) -> URL { folder(id).appending(path: "preview.mp4") }
  /// Something light to play while browsing: the small copy, or the film when any Mac plays it easily.
  func preview(_ id: String) -> URL? {
    if FileManager.default.fileExists(atPath: previewFile(id).path) { return previewFile(id) }
    guard let film = film(id), ["H.264", "HEVC"].contains(film.codec) else { return nil }
    return video(film)
  }
  func film(_ id: String?) -> Film? { films.first { $0.id == id } }

  func add(_ film: Film) {
    films.removeAll { $0.id == film.id }
    films.insert(film, at: 0)
    changed.insert(film.id)
    save()
  }
  func update(_ id: String, _ change: (inout Film) -> Void) {
    guard let i = films.firstIndex(where: { $0.id == id }) else { return }
    change(&films[i])
    changed.insert(id)
    save()
  }
  /// To the Trash, so a wrong click costs nothing.
  func remove(_ film: Film) {
    guard FileManager.default.fileExists(atPath: folder(film.id).path) else {
      films.removeAll { $0.id == film.id }
      return save()
    }
    NSWorkspace.shared.recycle([folder(film.id)]) { _, error in
      DispatchQueue.main.async {
        if let error {
          NSAlert(error: error).runModal()
        } else {
          self.films.removeAll { $0.id == film.id }
          self.save()
        }
      }
    }
  }

  /// Coalesces bursts, such as position updates.
  private func save() {
    guard !saving else { return }
    saving = true
    DispatchQueue.main.async { [self] in
      saving = false
      saveNow()
    }
  }
  func saveNow() {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? encoder.encode(films).write(to: index, options: .atomic)
    for film in films where changed.contains(film.id) {
      try? encoder.encode(film).write(to: record(film.id), options: .atomic)
    }
    changed = []
  }

  // MARK: Files from elsewhere

  /// `move` takes the original away. Otherwise APFS clones it, which needs no extra space.
  func bringIn(_ files: [URL], move: Bool) async -> [String] {
    var problems = [String]()
    for file in files {
      let name = file.deletingPathExtension().lastPathComponent
      // Files saved by yt-dlp end in the YouTube video ID.
      var match = name.firstMatch(of: /^(.*?)\s*\[([A-Za-z0-9_-]{11})\]$/)
      if let tag = match?.2, tag.wholeMatch(of: /[A-Za-z]+-\d{3,4}p/) != nil { match = nil }  // [WEBDL-1080p]
      let id = match.map { String($0.2) } ?? UUID().uuidString
      if films.contains(where: { $0.id == id }) {
        problems.append("\(name)：片库里已经有这个视频")
        continue
      }
      if FileManager.default.fileExists(atPath: folder(id).appending(path: "job.json").path) {
        problems.append("\(name)：正在下载同一个视频，请先取消下载")
        continue
      }
      do {
        var film = Film(id: id, title: match.map { String($0.1) } ?? name)
        film.videoFile = "video." + file.pathExtension.lowercased()
        if match != nil { film.page = YouTube.page(id) }
        try await MediaFacts.read(file).apply(to: &film)
        let target = folder(id).appending(path: film.videoFile)
        try await Task.detached {
          let files = FileManager.default
          try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
          if move { try files.moveItem(at: file, to: target) } else { try files.copyItem(at: file, to: target) }
        }.value
        add(film)
      } catch {
        problems.append("\(name)：\(error.localizedDescription)")
      }
    }
    return problems
  }
}

/// What the file itself says, rather than what a web page claimed.
struct MediaFacts {
  var duration = 0.0
  var size = CGSize.zero
  var frameRate = 0.0
  var dynamicRange = "SDR"
  var codec = ""
  var bytes: Int64 = 0

  static func read(_ file: URL) async throws -> MediaFacts {
    let asset = AVURLAsset(url: file)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw MediaError("没有视频轨道")
    }
    var facts = MediaFacts()
    let (size, rate, transform, formats) = try await track.load(
      .naturalSize, .nominalFrameRate, .preferredTransform, .formatDescriptions)
    let turned = size.applying(transform)
    facts.size = CGSize(width: abs(turned.width), height: abs(turned.height))
    facts.frameRate = Double(rate)
    facts.duration = try await asset.load(.duration).seconds
    if let format = formats.first {
      let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
      if transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String { facts.dynamicRange = "HDR" }
      if transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { facts.dynamicRange = "HDR10" }
      switch format.mediaSubType.rawValue {
      case kCMVideoCodecType_AV1: facts.codec = "AV1"
      case kCMVideoCodecType_VP9: facts.codec = "VP9"
      case kCMVideoCodecType_HEVC: facts.codec = "HEVC"
      case kCMVideoCodecType_H264: facts.codec = "H.264"
      default: facts.codec = format.mediaSubType.description
      }
    }
    facts.bytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    return facts
  }
  func apply(to film: inout Film) {
    film.duration = duration
    film.width = Int(size.width)
    film.height = Int(size.height)
    film.frameRate = frameRate
    film.dynamicRange = dynamicRange
    film.codec = codec
    film.bytes = bytes
  }
}
