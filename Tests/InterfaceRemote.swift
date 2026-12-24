import AppKit

// Compiled only into the interface test build. Keeps the window behind the desktop picture, out of
// the user's way, and lets a script drive it:
//   swift -e 'import Foundation; DistributedNotificationCenter.default().postNotificationName(.init("av1.remote"), object: "play", deliverImmediately: true)'
extension Delegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    setvbuf(stdout, nil, _IOLBF, 0)
    NSApp.setActivationPolicy(.accessory)
    VideoSurface.ignoresOcclusion = true
    AppModel.shared.downloads.announce = { print("announced \($0.title)") }  // Not a real notification.
    for window in NSApp.windows where window.canBecomeKey {
      window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
      window.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
      window.orderBack(nil)
    }
    DistributedNotificationCenter.default().addObserver(forName: .init("av1.remote"), object: nil, queue: .main) { note in
      let words = (note.object as? String ?? "").split(separator: " ").map(String.init)
      MainActor.assumeIsolated { Self.perform(words) }
    }
  }
  static func perform(_ words: [String]) {
    let app = AppModel.shared
    switch words.first {
    case "move": app.move(Int(words[1])!)
    case "select": app.select(words[1])
    case "play": app.playSelection()
    case "browse":  // As if somebody were looking, which starts what plays behind the library.
      app.windowIsVisible = words[1] == "on"
      app.appIsActive = words[1] == "on"
    case "close": app.closePlayer()
    case "toggle": app.player?.togglePlay()
    case "seek": app.player?.seek(Double(words[1])!)
    case "skip": app.player?.skip(Double(words[1])!)
    case "volume": app.player?.volume = Float(words[1])!
    case "mute": app.player?.toggleMute()
    case "speed": app.player?.speed = Float(words[1])!
    case "download": app.download(words[1])
    case "cancel": app.downloads.cancel(words[1])
    case "offer": app.offer([URL(fileURLWithPath: words[1])])
    case "bringin": Task { print(await app.library.bringIn([URL(fileURLWithPath: words.dropFirst().joined(separator: " "))], move: false)) }
    case "size": NSApp.windows.first?.setContentSize(NSSize(width: Int(words[1])!, height: Int(words[2])!))
    case "key":
      // Through the window, like a real key press, so focus and handlers are tested too.
      let special: [String: (UInt16, Int)] = [
        "left": (123, NSLeftArrowFunctionKey), "right": (124, NSRightArrowFunctionKey), "up": (126, NSUpArrowFunctionKey),
        "down": (125, NSDownArrowFunctionKey), "return": (36, 13), "space": (49, 32), "escape": (53, 27),
      ]
      let (code, scalar) = special[words[1]] ?? (0, Int(words[1].unicodeScalars.first!.value))
      let text = String(UnicodeScalar(scalar)!)
      guard let window = NSApp.windows.first(where: { $0.canBecomeKey }) else { return }
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        window.sendEvent(NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: code > 122 ? [.function, .numericPad] : [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
      }
    case "quit": NSApp.terminate(nil)
    case "shot":
      // The window server has the finished picture even though the window is hidden. A process may read its
      // own windows without the screen recording permission. The SDK no longer declares the function.
      typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
      guard let window = NSApp.windows.first(where: { $0.canBecomeKey }),
        let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
        let image = unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue()
      else { return print("no picture") }
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: words[1]), options: .atomic)
    case "stats":
      let p = app.player
      try? "\(p?.time ?? -1) playing \(p?.isPlaying ?? false) buffering \(p?.isBuffering ?? false) \(String(describing: p?.engine?.statistics)) selection \(app.selection ?? "-") volume \(p?.volume ?? -1) muted \(p?.engine?.isMuted ?? false) jobs \(app.downloads.jobs.map { "\($0.state) \($0.done)/\($0.total)" }) notice \(app.notice ?? "-") failure \(p?.failure ?? "-") films \(app.library.films.map(\.title))"
        .write(toFile: words[1], atomically: true, encoding: .utf8)
    default: break
    }
  }
}
