import AVFoundation

// Drives the library and the downloads without a window, the network, the login, the Trash or a
// notification. Everything is written below the home folder that test.sh sets for this program.

@main @MainActor
struct LibraryCheck {
  static let files = FileManager.default
  static let run = URL.homeDirectory.appending(path: "run-\(getpid())")
  static var failures = 0

  static func expect(_ condition: Bool, _ what: String) {
    if !condition {
      failures += 1
      print("  FAIL", what)
    }
  }

  static func main() async throws {
    setvbuf(stdout, nil, _IOLBF, 0)  // What was printed must survive a crash.
    URLProtocol.registerClass(Offline.self)
    URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
    // The user's own library must stay out of reach, whatever goes wrong below.
    guard URL.homeDirectory.path != String(cString: getpwuid(getuid()).pointee.pw_dir),
      URL.applicationSupportDirectory.path.hasPrefix(URL.homeDirectory.path)
    else {
      print("Run this through test.sh, which sets CFFIXED_USER_HOME.")
      exit(2)
    }
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--quit" {
      return try await quitInTheMiddle(URL(fileURLWithPath: CommandLine.arguments[2]))
    }
    let tests = [
      ("tags", tags), ("repeats", repeats), ("interrupted", interrupted), ("late poster", latePoster), ("import and download", importAndDownload), ("trash", trash), ("damage", damage), ("download", download),
      ("early", early), ("many", many), ("scene", scene), ("scene again", sceneAgain), ("no scene", noScene), ("cancel", cancel), ("cancel late", cancelLate), ("again", again), ("safari", safari), ("same link", sameLink), ("quit", quit),
    ]
    let chosen = CommandLine.arguments.dropFirst()
    for (name, test) in tests where chosen.isEmpty || chosen.contains(name) {
      let before = failures, folder = run.appending(path: name)
      do {
        try prepare(folder)
        _ = try await clip(folder, "film", seconds: 2)
        try await test(folder)
      } catch { expect(false, error.localizedDescription) }
      print(failures == before ? "PASS" : "FAIL", name)
    }
    if failures > 0 { exit(1) }
    try files.removeItem(at: run)
  }

  // MARK: Adding files

  /// A bracket of 11 characters at the end of a name is often a tag, not a YouTube video ID.
  static func tags(_ folder: URL) async throws {
    let library = LibraryStore()
    for tag in ["Official-MV", "Fancam-4K60", "Music-Video", "WEBDL-1080p"] {
      let first = try await clip(folder, "First [\(tag)]", seconds: 1), second = try await clip(folder, "Second [\(tag)]", seconds: 2)
      let problems = await library.bringIn([first, second], move: false)
      expect(problems.isEmpty, "[\(tag)] refused: \(problems)")
      for name in ["First [\(tag)]", "Second [\(tag)]"] {
        let film = library.films.first { $0.title == name }
        expect(film != nil, "\(name) lost its title or is missing: \(library.films.map(\.title))")
        expect(film?.page == nil, "\(name) got a YouTube page")
      }
    }
  }

  static func repeats(_ folder: URL) async throws {
    let library = LibraryStore(), id = "dQw4w9WgXcQ"
    let film = try await clip(folder, "Song [\(id)]", seconds: 2)
    expect(await library.bringIn([film], move: false).isEmpty, "a file from YouTube was refused")
    expect(library.film(id)?.title == "Song" && library.film(id)?.page == YouTube.page(id), "the video ID was not recognized")

    // The same film again: the same file, and another quality of it.
    expect(await library.bringIn([film], move: true).count == 1, "the same file came in twice")
    expect(files.fileExists(atPath: film.path), "a refused file was taken away")
    let small = try await clip(folder.appending(path: "small"), "Song [\(id)]", seconds: 2, width: 160)
    expect(await library.bringIn([small], move: false).count == 1, "another quality of the same video came in")
    library.update(id) { ($0.title, $0.channel) = ("Song (Official Video)", "Singer") }  // As YouTube calls it.
    expect(await library.bringIn([small], move: false).count == 1, "another quality came in after the title had changed")

    // Another film that only shares the bracket.
    let other = try await clip(folder, "Other [\(id)]", seconds: 4)
    expect(await library.bringIn([other], move: false).isEmpty, "another film with the same bracket was refused")
    expect(library.films.contains { $0.title == "Other [\(id)]" && $0.page == nil }, "another film lost its title")
    expect(library.film(id)?.duration.rounded() == 2, "the first film was replaced")

    // Two recordings of one song have the same length. Nobody has confirmed that this is a video ID.
    let left = try await clip(folder, "Left [CloseUp-4KQ]", seconds: 3), right = try await clip(folder, "Right [CloseUp-4KQ]", seconds: 3)
    expect(await library.bringIn([left, right], move: false).isEmpty, "a film of the same length was refused")
    expect(library.films.contains { $0.title == "Right [CloseUp-4KQ]" }, "the second recording is missing")

    // A tag does not hide a file that is already there.
    let tagged = try await clip(folder, "Tagged [Official-MV]", seconds: 1)
    let count = library.films.count
    expect(await library.bringIn([tagged, tagged], move: false).count == 1, "the same tagged file came in twice")
    expect(library.films.count == count + 1, "\(library.films.count - count) films came in instead of one")

    // Version 2.1 and earlier used the tag as the ID.
    var old = Film(id: "Fancam-4K60", title: "Old")
    try files.createDirectory(at: library.folder(old.id), withIntermediateDirectories: true)
    old.duration = 100
    library.add(old)
    let new = try await clip(folder, "New [Fancam-4K60]", seconds: 1)
    expect(await library.bringIn([new], move: false).isEmpty, "a film was refused because of an old one")
    expect(library.films.contains { $0.title == "New [Fancam-4K60]" }, "the new film lost its title")

    let busy = try await clip(folder, "Busy [aqz-KE-bpKQ]", seconds: 1)
    try files.createDirectory(at: library.folder("aqz-KE-bpKQ"), withIntermediateDirectories: true)
    try Data().write(to: library.folder("aqz-KE-bpKQ").appending(path: "job.json"))
    expect(await library.bringIn([busy], move: false).first?.contains("正在下载") == true, "a running download was overwritten")
  }

  /// The app ended while a film was being copied in. Half of it lies in its folder and nothing describes it.
  static func interrupted(_ folder: URL) async throws {
    let library = LibraryStore(), id = "dQw4w9WgXcQ", bin = folder.appending(path: "Trash")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    library.recycle = { item, done in
      do {
        try files.moveItem(at: item, to: bin.appending(path: item.lastPathComponent))
        done(nil)
      } catch { done(error) }
    }
    let film = try await clip(folder, "Song [\(id)]", seconds: 2), whole = try Data(contentsOf: film)
    try files.createDirectory(at: library.folder(id), withIntermediateDirectories: true)
    try whole.prefix(whole.count / 2).write(to: library.folder(id).appending(path: "video.mp4"))
    let problems = await library.bringIn([film], move: false)
    expect(problems.isEmpty, "the film can never come in again: \(problems)")
    expect((try? Data(contentsOf: library.folder(id).appending(path: "video.mp4"))) == whole, "the film is not whole")
    expect((try? Data(contentsOf: bin.appending(path: "video.mp4")))?.count == whole.count / 2, "the rest is not in the Trash")

    // Twice at once: the second must not take the first for a rest.
    let twin = try await clip(folder, "Twin [CloseUp-4KQ]", seconds: 2)
    async let one = library.bringIn([twin], move: false)
    async let two = library.bringIn([twin], move: false)
    let answers = await one + two
    expect(answers.count == 1, "twice at once: \(answers)")
    expect(library.films.filter { $0.id == "CloseUp-4KQ" }.count == 1, "twice at once: not one film")
    expect(files.contentsEqual(atPath: twin.path, andPath: library.folder("CloseUp-4KQ").appending(path: "video.mp4").path), "twice at once: the film is not whole")

    // A folder with a record of its own is a film, even when the record cannot be read.
    let other = "aqz-KE-bpKQ"
    try files.createDirectory(at: library.folder(other), withIntermediateDirectories: true)
    try whole.write(to: library.folder(other).appending(path: "video.mp4"))
    try Data(count: 300).write(to: library.folder(other).appending(path: "film.json"))
    let again = try await clip(folder, "Other [\(other)]", seconds: 1)
    expect(await library.bringIn([again], move: false).count == 1, "a film with a damaged record was replaced")
    expect((try? Data(contentsOf: library.folder(other).appending(path: "video.mp4"))) == whole, "a film with a damaged record is gone")
  }

  /// While a film is being copied in, a download of it must not start. Cancelling that download would
  /// delete the folder, and with "move" the original is gone already.
  static func importAndDownload(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library), bin = folder.appending(path: "Trash")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    let film = try await clip(folder, "Song [\(first)]", seconds: 2), whole = try Data(contentsOf: film)
    try files.createDirectory(at: library.folder(first), withIntermediateDirectories: true)
    try whole.prefix(100).write(to: library.folder(first).appending(path: "video.mp4"))
    var refused = false
    library.recycle = { item, done in  // Called in the middle of the import.
      do {
        try files.moveItem(at: item, to: bin.appending(path: item.lastPathComponent))
      } catch { expect(false, error.localizedDescription) }
      if case .started = downloads.add("https://youtu.be/\(first)", quality: .best) {} else { refused = true }
      done(nil)
    }
    let problems = await library.bringIn([film], move: true)
    expect(refused, "a download started during the import")
    downloads.cancel(first)
    expect(problems.isEmpty && library.film(first) != nil, "the import failed: \(problems)")
    expect((try? Data(contentsOf: library.folder(first).appending(path: "video.mp4"))) == whole, "the film is gone")
    expect(calls(folder).isEmpty, "yt-dlp: \(calls(folder))")
  }

  /// A poster that arrives after its film was deleted must not bring the folder back. "Put Back" would
  /// find the place taken.
  static func latePoster(_ folder: URL) async throws {
    let library = LibraryStore(), id = "dQw4w9WgXcQ"
    Offline.picture = Data(count: 6000)
    defer { Offline.picture = nil }
    expect(await YouTube.poster(id, to: library.poster(id)) == false, "a poster was saved for a film that is gone")
    expect(!files.fileExists(atPath: library.folder(id).path), "the poster brought the folder back")
    try files.createDirectory(at: library.folder(id), withIntermediateDirectories: true)
    expect(await YouTube.poster(id, to: library.poster(id)), "a film that is there got no poster")
  }

  // MARK: The library on disk

  static func trash(_ folder: URL) async throws {
    let library = LibraryStore(), bin = folder.appending(path: "Trash")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    library.recycle = { item, done in
      do {
        try files.moveItem(at: item, to: bin.appending(path: item.lastPathComponent))
        done(nil)
      } catch { expect(false, "\(error.localizedDescription)") }  // The app would show an alert.
    }
    for name in ["One", "Two", "Three"] {
      _ = await library.bringIn([try await clip(folder, name, seconds: 1)], move: true)
      try await Task.sleep(for: .seconds(1))  // Dates are saved in whole seconds.
    }
    let film = library.films[1]
    library.update(film.id) { $0.position = 0.5 }
    library.saveNow()
    library.remove(film)
    await wait("the film to leave the library") { library.film(film.id) == nil }
    library.saveNow()
    expect(files.fileExists(atPath: bin.appending(path: "\(film.id)/video.mp4").path), "the film is not in the Trash")
    expect(LibraryStore().films.map(\.title) == ["Three", "One"], "the next launch shows \(LibraryStore().films.map(\.title))")

    // Finder's "Put Back".
    try files.moveItem(at: bin.appending(path: film.id), to: library.folder(film.id))
    let next = LibraryStore()
    expect(next.films.map(\.title) == ["Three", "Two", "One"], "after putting it back: \(next.films.map(\.title))")
    expect(next.film(film.id)?.position == 0.5, "the film forgot where it was")
    expect(files.fileExists(atPath: next.video(film).path), "the film has no video")

    // A film whose files are gone already only leaves the list.
    try files.moveItem(at: next.folder(film.id), to: bin.appending(path: film.id))
    next.recycle = { _, _ in expect(false, "there was nothing to move to the Trash") }
    next.remove(film)
    expect(next.film(film.id) == nil, "a film without files stays in the library")
  }

  static func damage(_ folder: URL) async throws {
    let library = LibraryStore(), index = library.root.appending(path: "library.json")
    for name in ["One", "Two [dQw4w9WgXcQ]", "Three"] { _ = await library.bringIn([try await clip(folder, name, seconds: 1)], move: false) }
    library.update("dQw4w9WgXcQ") { $0.position = 0.5 }
    library.saveNow()
    let good = try Data(contentsOf: index), ids = Set(library.films.map(\.id))

    for (what, bad) in [("cut off", good.prefix(good.count / 2)), ("empty", Data()), ("zeros", Data(count: good.count))] {
      try bad.write(to: index)
      let found = LibraryStore()
      expect(found.recovered, "\(what): nobody was told")
      expect(Set(found.films.map(\.id)) == ids, "\(what): \(found.films.count) of 3 films came back")
      expect(found.film("dQw4w9WgXcQ")?.title == "Two" && found.film("dQw4w9WgXcQ")?.position == 0.5, "\(what): details are lost")
      let copies = try files.contentsOfDirectory(at: library.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("library-unreadable") }
      expect(copies.contains { (try? Data(contentsOf: $0)) == Data(bad) }, "\(what): the damaged index was not kept")
      for copy in copies { try files.removeItem(at: copy) }
      found.saveNow()
      let next = LibraryStore()
      expect(!next.recovered && Set(next.films.map(\.id)) == ids, "\(what): the index was not repaired")
    }
    try files.removeItem(at: index)
    expect(Set(LibraryStore().films.map(\.id)) == ids, "missing: films are lost")

    // Playing saves the index and the film's own record together, so a power failure can hit both.
    let both = LibraryStore(), other = both.films.first { $0.title == "One" }!
    both.saveNow()
    for id in [other.id, "dQw4w9WgXcQ"] { try Data(count: 300).write(to: both.folder(id).appending(path: "film.json")) }
    try Data(count: 300).write(to: index)
    let found = LibraryStore()
    expect(Set(found.films.map(\.id)) == ids, "index and records: \(found.films.count) of 3 films came back")
    expect(found.film("dQw4w9WgXcQ")?.page == YouTube.page("dQw4w9WgXcQ"), "a film from YouTube lost its page")
    await wait("the facts to be read again") { found.film(other.id)?.duration == 1 && found.film(other.id)?.width == 320 }
    found.saveNow()
    expect(Set(LibraryStore().films.map(\.id)) == ids, "index and records: the library was not repaired")
  }

  // MARK: Downloads

  static let first = "aaaaaaaaaaA", second = "bbbbbbbbbbE"
  static var announced: [String] = []
  static func center(_ library: LibraryStore) -> DownloadCenter {
    let downloads = DownloadCenter(library: library)
    downloads.announce = { announced.append($0.id) }
    return downloads
  }
  static func add(_ id: String, to downloads: DownloadCenter) {
    if case .started = downloads.add("https://youtu.be/\(id)", quality: .best) { return }
    expect(false, "\(id) did not start")
  }

  static func download(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library)
    add(first, to: downloads)
    await wait("the download") { downloads.jobs.isEmpty }
    let film = library.film(first)
    expect(film?.title == "Title \(first)" && film?.channel == "Channel" && film?.duration == 2, "wrong details: \(String(describing: film))")
    expect(contents(library.folder(first)) == ["film.json", "preview.mp4", "video.mp4"] || contents(library.folder(first)) == ["preview.mp4", "video.mp4"],
      "left behind: \(contents(library.folder(first)))")
    expect(calls(folder) == ["start \(first) from 0", "login yes", "end \(first)"], "yt-dlp: \(calls(folder))")
    expect(!files.fileExists(atPath: LoginHelper.file(first).path), "the login stays on the disk")
    expect(announced == [first], "announced \(announced)")
    expect(Offline.asked > 0, "the network was not replaced")
    if case .alreadyHere = downloads.add("https://youtu.be/\(first)", quality: .best) {} else { expect(false, "the film was downloaded twice") }
  }

  /// The small copy arrives while the film is on screen as a download. The backdrop has to hear of it.
  static func early(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library)
    try hold(folder)
    add(first, to: downloads)
    await wait("news of the small copy") { library.sharpened.contains(first) }
    expect(!downloads.jobs.isEmpty && library.backdrop(first) == library.previewFile(first), "the backdrop does not use the small copy")
    try release(folder)
    await wait("the download") { downloads.jobs.isEmpty }
    expect(!library.sharpened.contains(first), "news of a scene would go unnoticed")
  }

  /// Writes a film that needs a scene. Returns nil without an ffmpeg that can.
  static func heavy(_ folder: URL, _ name: String, size: String, hdr: Bool = false) throws -> URL? {
    guard let ffmpeg = YouTube.find("ffmpeg") else { return nil }
    let file = folder.appending(path: name + ".mp4"), process = Process()
    process.executableURL = ffmpeg
    process.arguments = [
      "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=\(size):r=30:d=4", "-pix_fmt", hdr ? "yuv420p10le" : "yuv420p",
      "-c:v", "libsvtav1", "-preset", "12", "-svtav1-params",
      hdr ? "color-primaries=9:transfer-characteristics=18:matrix-coefficients=9" : "color-primaries=1:transfer-characteristics=1:matrix-coefficients=1",
      file.path,
    ]
    process.environment = ["SVT_LOG": "1"]
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? file : nil
  }

  /// A film with only a small copy gets a sharp scene for the backdrop, once, and keeps the copy.
  static func scene(_ folder: URL) async throws {
    for (name, size, hdr, width, height) in [("wide", "1920x1080", false, 1920.0, 1080.0), ("huge", "4100x2164", true, 3840, 2026), ("tall", "1080x1920", false, 1080, 1920)] {
      guard let file = try heavy(folder, name, size: size, hdr: hdr) else { return print("  no ffmpeg with SVT-AV1: skipped") }
      var library = LibraryStore()
      expect(await library.bringIn([file], move: false).isEmpty, "\(name) was refused")
      guard let film = library.films.first(where: { $0.title == name }) else { return expect(false, "\(name) is missing") }
      let copy = library.previewFile(film.id), scene = library.sceneFile(film.id)
      try Data("small copy".utf8).write(to: copy)
      expect(library.backdrop(film.id) == copy, "\(name): nothing to show before the scene")
      var downloads = center(library)
      await wait("the scene of \(name)") { library.sharpened.contains(film.id) }
      let facts = try await MediaFacts.read(scene)
      expect(facts.codec == "HEVC" && abs(facts.size.width - width) < 2 && facts.size.height == height, "\(name): \(facts)")
      expect(facts.dynamicRange == (hdr ? "HDR" : "SDR"), "\(name): \(facts.dynamicRange)")
      expect(abs(facts.duration - 3.2) < 0.2, "\(name): \(facts.duration) seconds")
      expect(library.backdrop(film.id) == scene && library.preview(film.id) == copy, "\(name): the wrong copy is used")
      expect(try Data(contentsOf: copy) == Data("small copy".utf8), "\(name): the small copy was replaced")
      expect(!contents(library.folder(film.id)).contains { $0.hasPrefix("part-") }, "\(name): left behind \(contents(library.folder(film.id)))")
      // The next launch has nothing to do.
      library = LibraryStore()
      downloads = center(library)
      for _ in 0..<50 {
        try await Task.sleep(for: .milliseconds(10))
        if contents(library.folder(film.id)).contains(where: { $0.hasPrefix("part-") }) { return expect(false, "\(name): made again") }
      }
      _ = downloads
    }
  }

  /// A film that was deleted and downloaded again gets its scene again. Parts of another format, which
  /// an earlier version asked for, do not stay.
  static func sceneAgain(_ folder: URL) async throws {
    guard let file = try heavy(folder, "heavy", size: "1920x1080") else { return }
    try files.removeItem(at: folder.appending(path: "film.mp4"))
    try files.moveItem(at: file, to: folder.appending(path: "film.mp4"))
    let library = LibraryStore(), downloads = center(library)
    library.recycle = { url, done in
      try? files.removeItem(at: url)
      done(nil)
    }
    for time in ["first", "second"] {
      try files.createDirectory(at: library.folder(first), withIntermediateDirectories: true)
      try Data("old".utf8).write(to: library.folder(first).appending(path: "part-136.mp4"))
      add(first, to: downloads)
      await wait("the \(time) scene") { downloads.jobs.isEmpty && library.sharpened.contains(first) }
      expect(contents(library.folder(first)) == ["film.json", "preview.mp4", "scene.mp4", "video.mp4"], "\(time): \(contents(library.folder(first)))")
      if let film = library.film(first) { library.remove(film) }
      await wait("the film to go") { library.film(first) == nil && !files.fileExists(atPath: library.folder(first).path) }
    }
  }

  /// Without a scene, the backdrop keeps what it had.
  static func noScene(_ folder: URL) async throws {
    guard let file = try heavy(folder, "damaged", size: "1920x1080"), let small = try heavy(folder, "small", size: "1280x720") else { return }
    let library = LibraryStore()
    expect(await library.bringIn([file, small, folder.appending(path: "film.mp4")], move: false).isEmpty, "a film was refused")
    for film in library.films where film.title != "film" { try Data("small copy".utf8).write(to: library.previewFile(film.id)) }
    guard let damaged = library.films.first(where: { $0.title == "damaged" }), let light = library.films.first(where: { $0.title == "film" }) else {
      return expect(false, "a film is missing")
    }
    let video = library.video(damaged), bytes = try Data(contentsOf: video)
    try Data(count: bytes.count).write(to: video)
    let downloads = center(library)
    try await Task.sleep(for: .seconds(1.5))
    expect(library.backdrop(damaged.id) == library.previewFile(damaged.id), "damaged: the old copy is not used")
    expect(library.backdrop(light.id) == library.video(light), "a film that every Mac plays is not used itself")
    for film in library.films {
      expect(!contents(library.folder(film.id)).contains { $0.hasPrefix("part-") || $0 == "scene.mp4" }, "\(film.title): \(contents(library.folder(film.id)))")
    }
    // Playing goes first.
    try bytes.write(to: video)
    var playing = true
    let again = center(library)
    again.isPlaying = { playing }
    for _ in 0..<50 {
      try await Task.sleep(for: .milliseconds(20))
      if contents(library.folder(damaged.id)).contains(where: { $0.hasPrefix("part-") || $0 == "scene.mp4" }) { return expect(false, "a scene is made while a film plays") }
    }
    playing = false
    await wait("the scene after playing") { library.sharpened.contains(damaged.id) }
    _ = downloads
  }

  /// A download must notice every time that yt-dlp has ended.
  static func many(_ folder: URL) async throws {
    setenv("YT_DLP", "/bin/echo", 1)
    let ended = Box<Int>()
    Task.detached {
      for i in 1...500 {
        try? await YouTube.run(["@P 1 2 3 4"]) { _ in }
        ended.value = i
      }
    }
    await wait("the end of 500 processes, \(ended.value ?? 0) came") { ended.value == 500 }
  }

  static func cancel(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library), third = "cccccccccc4"
    try hold(folder)
    for id in [first, second, third] { add(id, to: downloads) }
    await wait("the first part") { partial(library, first) > 0 }
    let process = pid(folder)
    downloads.cancel(first)
    expect(downloads.jobs.map(\.id) == [second, third], "the list still has \(downloads.jobs.map(\.id))")
    expect(!files.fileExists(atPath: library.folder(first).path), "files of the cancelled download remain")
    await wait("yt-dlp to end") { kill(process, 0) != 0 }
    await wait("the login to be deleted") { !files.fileExists(atPath: LoginHelper.file(first).path) }

    // The next one starts by itself. One that never ran leaves nothing either.
    await wait("the second download") { partial(library, second) > 0 }
    downloads.cancel(third)
    expect(!files.fileExists(atPath: library.folder(third).path), "files of the waiting download remain")
    try release(folder)
    await wait("the second film") { downloads.jobs.isEmpty }
    expect(library.films.map(\.id) == [second], "the library has \(library.films.map(\.id))")
    expect(announced == [second], "announced \(announced)")
    expect(calls(folder).filter { $0.hasPrefix("start") }.count == 2, "yt-dlp: \(calls(folder))")
    expect(LibraryStore().films.map(\.id) == [second] && center(LibraryStore()).jobs.isEmpty, "a cancelled download came back")

    // A film that was put back from the Trash while the app was running must survive.
    library.saveNow()
    try files.copyItem(at: library.folder(second), to: library.folder(third))
    let kept = contents(library.folder(third))
    try hold(folder)
    add(third, to: downloads)
    await wait("the third download") { partial(library, third) > 0 }
    downloads.cancel(third)
    expect(contents(library.folder(third)) == kept, "cancelling left \(contents(library.folder(third))) of \(kept)")
  }

  /// The file is complete, and the app is reading what is in it.
  static func cancelLate(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library), before = failures
    for round in 1...10 where failures == before {
      add(first, to: downloads)
      let end = Date() + 20
      while !files.fileExists(atPath: library.folder(first).appending(path: "video.mp4").path), !downloads.jobs.isEmpty, Date() < end {
        await Task.yield()
      }
      if round % 2 == 0 { usleep(200_000) }  // A busy app: the facts are there, but the task has not gone on yet.
      downloads.cancel(first)
      add(second, to: downloads)
      await wait("the next film") { downloads.jobs.isEmpty }
      try await Task.sleep(for: .milliseconds(100))
      expect(library.films.map(\.id) == [second], "the library has \(library.films.map(\.id))")
      for film in library.films {
        try files.removeItem(at: library.folder(film.id))
        library.remove(film)
      }
    }
    expect(!announced.contains(first), "a cancelled film was announced")
  }

  /// Cancel and start the same film at once, while the helper is still fetching the first login.
  static func again(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library)
    try hold(folder)
    LoginHelper.delays = [1]
    add(first, to: downloads)
    await wait("the helper") { LoginHelper.delays.isEmpty }
    downloads.cancel(first)
    add(first, to: downloads)
    await wait("both logins") { LoginHelper.finished == 2 && !calls(folder).isEmpty }
    try await Task.sleep(for: .milliseconds(200))
    try release(folder)
    await wait("the film") { downloads.jobs.isEmpty }
    expect(calls(folder) == ["start \(first) from 0", "login yes", "end \(first)"], "yt-dlp: \(calls(folder))")
    expect(library.film(first) != nil && announced == [first], "the film did not arrive")
    expect(!files.fileExists(atPath: LoginHelper.file(first).path), "the login stays on the disk")
  }

  /// Pasting the link of a download that failed tries again. While it runs, nothing starts twice.
  static func sameLink(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library), link = "https://youtu.be/\(first)"
    let refuse = folder.appending(path: "refuse")
    try Data().write(to: refuse)
    add(first, to: downloads)
    if case .running = downloads.add(link, quality: .best) {} else { expect(false, "a running download was not recognized") }
    await wait("the refusal") { if case .failed = downloads.jobs.first?.state { true } else { false } }
    add(first, to: downloads)
    await wait("the second try") { calls(folder).count == 4 }
    await wait("the second refusal") { if case .failed = downloads.jobs.first?.state { true } else { false } }
    try files.removeItem(at: refuse)
    if case .started = downloads.add(link, quality: .hd) {} else { expect(false, "another quality did not start") }
    expect(downloads.jobs.count == 1 && downloads.jobs.first?.quality == YouTube.Quality.hd.rawValue, "the new quality was ignored")
    await wait("the film") { downloads.jobs.isEmpty }
    expect(library.film(first) != nil && calls(folder).filter { $0.hasPrefix("start") }.count == 3, "yt-dlp: \(calls(folder))")
  }

  /// Safari's login is used only for the download it was asked for.
  static func safari(_ folder: URL) async throws {
    let library = LibraryStore(), downloads = center(library)
    LoginHelper.isInstalled = false
    try Data().write(to: folder.appending(path: "refuse"))
    add(first, to: downloads)
    await wait("the refusal") { downloads.jobs.first?.state == .failed(YouTube.botMessage) }
    downloads.retry(first, safariLogin: true)
    await wait("the second refusal") { calls(folder).count == 4 && downloads.jobs.first?.state == .failed(YouTube.botMessage) }
    downloads.cancel(first)
    try files.removeItem(at: folder.appending(path: "refuse"))
    add(first, to: downloads)
    await wait("the film") { downloads.jobs.isEmpty }
    expect(calls(folder).filter { $0.hasPrefix("login") } == ["login no", "login safari", "login no"], "yt-dlp: \(calls(folder))")
  }

  /// The app quits during a download, as a process of its own, and the next launch goes on.
  static func quit(_ folder: URL) async throws {
    try hold(folder)
    let app = Process()
    app.executableURL = Bundle.main.executableURL
    app.arguments = ["--quit", folder.path]
    try app.run()
    await wait("the app to quit") { !app.isRunning }
    let process = pid(folder)
    await wait("yt-dlp to end") { kill(process, 0) != 0 }
    expect(!files.fileExists(atPath: LoginHelper.file(first).path), "the login stays on the disk")

    let library = LibraryStore(), have = partial(library, first)
    expect(have > 0, "the first part was deleted")
    expect(library.films.isEmpty, "an unfinished film is in the library")
    try release(folder)
    let downloads = center(library)
    expect(downloads.jobs.map(\.id) == [first, second], "the next launch goes on with \(downloads.jobs.map(\.id))")
    expect(downloads.jobs.first?.title == "Title \(first)", "the title is lost")
    await wait("both films") { downloads.jobs.isEmpty }
    expect(calls(folder).filter { $0.hasPrefix("start") } == ["start \(first) from 0", "start \(first) from \(have)", "start \(second) from 0"],
      "yt-dlp: \(calls(folder))")
    for id in [first, second] {
      expect(files.contentsEqual(atPath: library.folder(id).appending(path: "video.mp4").path, andPath: folder.appending(path: "film.mp4").path), "\(id) is damaged")
      expect(!files.fileExists(atPath: library.folder(id).appending(path: "job.json").path), "\(id) would be downloaded again")
    }
    expect(Set(library.films.map(\.id)) == [first, second], "the library has \(library.films.map(\.id))")
  }
  static func quitInTheMiddle(_ folder: URL) async throws {
    LoginHelper.folder = folder
    let library = LibraryStore(), downloads = center(library)
    for id in [first, second] { add(id, to: downloads) }
    await wait("the first part") { partial(library, first) > 0 && downloads.jobs.first?.title.isEmpty == false }
    // The same as Delegate.applicationWillTerminate.
    downloads.suspend()
    library.saveNow()
    exit(failures == 0 ? 0 : 1)
  }

  // MARK: Tools

  static func prepare(_ folder: URL) throws {
    try files.createDirectory(at: folder.appending(path: "Library"), withIntermediateDirectories: true)
    let tool = folder.appending(path: "yt-dlp")
    try standIn.write(to: tool, atomically: true, encoding: .utf8)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    setenv("AV1_LIBRARY_DIR", folder.appending(path: "Library").path, 1)
    setenv("YT_DLP", tool.path, 1)
    (LoginHelper.folder, LoginHelper.delays, LoginHelper.finished, LoginHelper.isInstalled) = (folder, [], 0, true)
    announced = []
  }
  /// Takes the place of yt-dlp: a preview, then the film in two halves. It reports to the file "calls"
  /// and waits before the second half as long as there is a file "hold".
  static let standIn = """
    #!/bin/sh
    here=${0%/*} login=no
    for word; do
      case $last in
      -P) folder=$word ;;
      --cookies) [ -f "$word" ] && login=yes || login=lost; cookies=$word ;;
      --cookies-from-browser) login=$word ;;
      esac
      last=$word
    done
    id=${last#*v=} film="$folder/part-2+3.mp4"
    have=$(stat -f %z "$film.part" 2>/dev/null || echo 0)
    echo $$ > "$here/pid"
    echo "start $id from $have" >> "$here/calls"
    if [ -f "$here/refuse" ]; then
      echo "login $login" >> "$here/calls"
      echo "ERROR: Sign in to confirm you're not a bot" >&2
      exit 1
    fi
    echo "@I {\\"title\\": \\"Title $id\\", \\"channel\\": \\"Channel\\"}"
    if [ ! -f "$folder/part-1.mp4" ]; then cp "$here/film.mp4" "$folder/part-1.mp4"; fi
    echo "@F $folder/part-1.mp4"
    size=$(stat -f %z "$here/film.mp4")
    if [ $have = 0 ]; then head -c $((size / 2)) "$here/film.mp4" > "$film.part"; have=$((size / 2)); fi
    echo "@P $have $size NA 1000"
    while [ -f "$here/hold" ]; do sleep 0.02; done
    if [ -n "$cookies" ] && [ ! -f "$cookies" ]; then login=lost; fi
    echo "login $login" >> "$here/calls"
    tail -c +$((have + 1)) "$here/film.mp4" >> "$film.part"
    mv "$film.part" "$film"
    echo "end $id" >> "$here/calls"
    echo "@F $film"
    """
  static func hold(_ folder: URL) throws { try Data().write(to: folder.appending(path: "hold")) }
  static func release(_ folder: URL) throws { try files.removeItem(at: folder.appending(path: "hold")) }
  static func calls(_ folder: URL) -> [String] {
    ((try? String(contentsOf: folder.appending(path: "calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }
  static func pid(_ folder: URL) -> pid_t {
    pid_t(((try? String(contentsOf: folder.appending(path: "pid"), encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines)) ?? 0
  }
  static func contents(_ folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
  /// Bytes of a film that is still being downloaded.
  static func partial(_ library: LibraryStore, _ id: String) -> Int {
    (try? library.folder(id).appending(path: "part-2+3.mp4.part").resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
  }
  static func wait(_ what: @autoclosure () -> String, until condition: () -> Bool) async {
    let end = Date() + 20
    while !condition() {
      guard Date() < end else { return expect(false, "waited in vain for \(what())") }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  static var shade: UInt8 = 0
  /// Writes a small H.264 film. No two are the same, whatever their length.
  static func clip(_ folder: URL, _ name: String, seconds: Int, width: Int = 320) async throws -> URL {
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: name + ".mp4")
    let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: 160,
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)
    shade += 5
    for frame in 0..<seconds * 10 {
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, width, 160, kCVPixelFormatType_32BGRA, nil, &buffer)
      CVPixelBufferLockBaseAddress(buffer!, [])
      let bytes = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
      for i in 0..<CVPixelBufferGetBytesPerRow(buffer!) * 160 { bytes[i] = shade &+ UInt8(truncatingIfNeeded: i * Int(shade) / 64 + frame) }
      CVPixelBufferUnlockBaseAddress(buffer!, [])
      while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
      adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(frame), timescale: 10))
    }
    writer.endSession(atSourceTime: CMTime(value: Int64(seconds), timescale: 1))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error! }
    return file
  }
}

/// Takes the place of Sources/App/LoginHelper.swift, so that this program has no way to the user's login.
@MainActor
enum LoginHelper {
  nonisolated static var python: URL? { nil }
  static var isInstalled = true
  static var folder = URL.homeDirectory
  /// How many seconds the next calls take.
  static var delays: [Double] = []
  static var finished = 0
  static func file(_ id: String) -> URL { folder.appending(path: "cookies-\(id).txt") }

  static func cookies(for id: String) async -> URL? {
    guard isInstalled else { return nil }
    let delay = delays.isEmpty ? 0 : delays.removeFirst()
    // Like the real helper, it does not notice that the task has been cancelled.
    await withCheckedContinuation { done in DispatchQueue.main.asyncAfter(deadline: .now() + delay) { done.resume() } }
    try? Data("login".utf8).write(to: file(id))
    finished += 1
    return file(id)
  }
  static func discard(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
}

/// Answers every request with "no connection", or with a picture, so that nothing reaches the network.
final class Offline: URLProtocol {
  nonisolated(unsafe) static var asked = 0
  nonisolated(unsafe) static var picture: Data?
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    Self.asked += 1
    if let picture = Self.picture {
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: picture)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
  }
  override func stopLoading() {}
}
