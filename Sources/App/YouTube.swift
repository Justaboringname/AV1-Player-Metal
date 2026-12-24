import Foundation

/// Thin wrapper around the yt-dlp command line tool.
enum YouTube {
  /// The video ID of a YouTube address, or nil for anything else.
  static func videoID(in text: String) -> String? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let parts = URLComponents(string: text.contains("://") ? text : "https://" + text),
      ["http", "https"].contains(parts.scheme?.lowercased()), let host = parts.host?.lowercased()
    else { return nil }
    let path = parts.path.split(separator: "/").map(String.init)
    var id: String?
    if host == "youtu.be" {
      id = path.first
    } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
      if path.first == "watch" {
        id = parts.queryItems?.first { $0.name == "v" }?.value
      } else if path.count > 1, ["shorts", "embed", "live"].contains(path[0]) {
        id = path[1]
      }
    }
    return id?.wholeMatch(of: /[A-Za-z0-9_-]{11}/) == nil ? nil : id
  }
  /// Tells a video ID from a tag of the same length, such as "Official-MV" or "Fancam-4K60". IDs are
  /// 64-bit numbers, which leaves 16 possible last characters. Words and numbers joined by dashes are
  /// a tag; one ID in 270 looks like that by chance.
  static func isVideoID(_ text: Substring) -> Bool {
    text.wholeMatch(of: /[A-Za-z0-9_-]{10}[AEIMQUYcgkosw048]/) != nil
      && !text.split(whereSeparator: { $0 == "-" || $0 == "_" })
        .allSatisfy { $0.wholeMatch(of: /\d*([A-Z]?[a-z]+|[A-Z]*)\d*/) != nil }
  }
  static func page(_ id: String) -> URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }

  enum Quality: String, CaseIterable, Identifiable {
    case best = "最高画质"
    case uhd = "最高 4K"
    case hd = "最高 1080p"
    var id: String { rawValue }
    var height: Int { self == .best ? 4320 : self == .uhd ? 2160 : 1080 }
  }

  static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
  /// How to start yt-dlp. `YT_DLP` names another copy, which the download test uses.
  static var tool: (program: URL, arguments: [String])? {
    if let path = ProcessInfo.processInfo.environment["YT_DLP"] { return (URL(fileURLWithPath: path), []) }
    if let python = LoginHelper.python { return (python, ["-m", "yt_dlp"]) }
    return find("yt-dlp").map { ($0, []) }
  }
  static var isReady: Bool { tool != nil && find("ffmpeg") != nil }
  static func find(_ name: String) -> URL? {
    searchPath.split(separator: ":").map { URL(fileURLWithPath: "\($0)/\(name)") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }

  struct Details: Decodable {
    var title: String?
    var channel: String?
    var duration: Double?
  }
  enum Event {
    case details(Details)
    case progress(done: Double, total: Double, speed: Double)
    case file(URL)
  }

  /// Common switches. The user's own yt-dlp configuration is ignored so that results are predictable.
  private static func base(_ folder: URL) -> [String] {
    [
      "--ignore-config", "--no-update", "--no-playlist", "--no-warnings", "--match-filters", "!is_live",
      "-N", "12", "--continue", "--retries", "10", "--fragment-retries", "10", "--socket-timeout", "30",
      "-P", folder.path,
    ]
  }

  /// A small H.264 copy that any Mac decodes in hardware, for the backdrop while the film is on its way
  /// and for the slider. 1080p is the most that YouTube has in H.264.
  private static let small = "bv[height<=1080][vcodec^=avc1][ext=mp4]"

  /// The preview comes first in the same request, so it is ready long before the film.
  static func film(_ id: String, quality: Quality, to folder: URL, cookies: URL?, safariLogin: Bool) -> [String] {
    let limit = "[height<=\(quality.height)]"
    let film = "(bv\(limit)+ba/b\(limit)/bv+ba/b)"
    let login = cookies.map { ["--cookies", $0.path] } ?? (safariLogin ? ["--cookies-from-browser", "safari"] : [])
    return base(folder) + login + [
      "-f", "\(small),\(film)/\(film)",
      "-S", "res:\(quality.height),hdr,fps,vcodec:av01,acodec:mp4a",
      "--merge-output-format", "mp4", "-o", "part-%(format_id)s.%(ext)s",
      "--progress", "--newline", "--progress-template",
      "download:@P %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s %(progress.speed)s",
      "--print", "before_dl:@I %(.{title,channel,duration})j",
      "--print", "after_move:@F %(filepath)s", "--no-simulate", page(id).absoluteString,
    ]
  }

  /// Title, channel and poster from YouTube's public addresses, without yt-dlp.
  static func details(_ id: String) async -> Details? {
    struct Embed: Decodable {
      let title: String?
      let author_name: String?
    }
    var address = URLComponents(string: "https://www.youtube.com/oembed")!
    address.queryItems = [.init(name: "url", value: page(id).absoluteString), .init(name: "format", value: "json")]
    guard let (data, _) = try? await URLSession.shared.data(from: address.url!),
      let found = try? JSONDecoder().decode(Embed.self, from: data)
    else { return nil }
    return Details(title: found.title, channel: found.author_name)
  }
  static func poster(_ id: String, to file: URL) async -> Bool {
    for name in ["maxresdefault", "sddefault", "hqdefault"] {
      let address = URL(string: "https://i.ytimg.com/vi/\(id)/\(name).jpg")!
      if let (data, response) = try? await URLSession.shared.data(from: address),
        (response as? HTTPURLResponse)?.statusCode == 200, data.count > 5000
      {
        // Without its folder, the film was deleted in the meantime.
        return (try? data.write(to: file, options: .atomic)) != nil
      }
    }
    return false
  }

  /// Runs yt-dlp and reports its events. Cancelling the task ends the process.
  static func run(_ arguments: [String], event: @escaping @Sendable (Event) -> Void) async throws {
    guard let tool else { throw MediaError("没有找到 yt-dlp。") }
    let process = Process()
    process.executableURL = tool.program
    process.arguments = tool.arguments + arguments
    process.environment = [
      "PATH": searchPath, "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "PYTHONUNBUFFERED": "1",
      "TMPDIR": NSTemporaryDirectory(),
    ]
    let output = Pipe(), errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    process.standardInput = FileHandle.nullDevice
    // waitUntilExit() can miss the end of a process and then wait forever.
    let ended = AsyncStream<Void>.makeStream()
    process.terminationHandler = { _ in ended.continuation.finish() }
    try process.run()
    try await withTaskCancellationHandler {
      async let complaint = Task.detached { try? errors.fileHandleForReading.readToEnd() }.value
      for try await line in output.fileHandleForReading.bytes.lines {
        if let parsed = parse(line) { event(parsed) }
      }
      let text = String(decoding: await complaint ?? Data(), as: UTF8.self)
      for await _ in ended.stream {}
      try Task.checkCancellation()
      guard process.terminationStatus == 0 else { throw MediaError(explain(text)) }
    } onCancel: {
      process.terminate()
    }
  }

  static func parse(_ line: String) -> Event? {
    let body = String(line.dropFirst(3))
    switch line.prefix(2) {
    case "@I": return (try? JSONDecoder().decode(Details.self, from: Data(body.utf8))).map(Event.details)
    case "@F": return .file(URL(fileURLWithPath: body))
    case "@P":
      let numbers = body.split(separator: " ").map { Double($0) ?? 0 }
      guard numbers.count == 4 else { return nil }
      return .progress(done: numbers[0], total: max(numbers[1], numbers[2]), speed: numbers[3])
    default: return nil
    }
  }

  static let expiredMessage = "Safari 里的 YouTube 登录已失效。请在 Safari 重新登录 YouTube 后再试。"
  static let botMessage = "YouTube 暂时要求确认不是机器人。过一阵再试，或者用 Safari 的登录状态下载。"
  static let loginMessage = "YouTube 要求登录才能下载这个视频。"
  private static func explain(_ text: String) -> String {
    let lower = text.lowercased()
    if lower.contains("operation not permitted") || lower.contains("binarycookies") || lower.contains("cookies database") {
      return "没有权限读取 Safari 的登录状态。请在“系统设置 > 隐私与安全性 > 完全磁盘访问权限”里允许 AV1 Player，然后重新打开它。"
    }
    if lower.contains("not a bot") { return botMessage }
    if lower.contains("sign in") || lower.contains("cookies") { return loginMessage }
    if lower.contains("private video") { return "这是私享视频。" }
    if lower.contains("unavailable") { return "这个视频已不可用。" }
    if lower.contains("does not pass filter") { return "暂不支持直播。" }
    if lower.contains("timed out") || lower.contains("resolve") || lower.contains("connection") { return "网络连接失败，请稍后重试。" }
    if lower.contains("no space left") { return "磁盘空间不足。" }
    let last = text.split(separator: "\n").last { $0.contains("ERROR") } ?? "下载失败。"
    return String(last.prefix(220))
  }
}
