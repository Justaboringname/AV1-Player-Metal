import AVFoundation
import AppKit

// Drives the real engine, muted, in a window behind the desktop picture, and checks what the user
// would notice. Nothing appears on screen.
// usage: PlaybackCheck CLIP [--soak SECONDS] [--speed RATE] [--width POINTS]

@MainActor
final class Check: NSObject, NSApplicationDelegate {
  var engine: PlaybackEngine!
  var window: NSWindow!
  var failure: String?

  func applicationDidFinishLaunching(_ notification: Notification) {
    Task {
      do { try await run() } catch { finish("FAIL \(error)", 1) }
    }
  }
  func finish(_ text: String, _ code: Int32) -> Never {
    print(text)
    exit(code)
  }
  func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
  func blockMainThread(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }
  func expect(_ condition: Bool, _ text: String) {
    print(condition ? "PASS" : "FAIL", text, String(format: "(t=%.2f)", engine.currentTime))
    if !condition { finish("stopped", 1) }
  }
  func wait(_ limit: Double, until condition: () -> Bool) async -> Double {
    let start = CACurrentMediaTime()
    while !condition() && CACurrentMediaTime() - start < limit { await pause(0.01) }
    return CACurrentMediaTime() - start
  }
  var footprint: Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return Double(info.phys_footprint) / 1e9
  }
  var processor: Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
  }

  func run() async throws {
    VideoSurface.ignoresOcclusion = true
    SoftwareEngine.restDelay = 0.1
    let arguments = CommandLine.arguments
    func value(_ name: String) -> Double? {
      arguments.firstIndex(of: name).flatMap { Double(arguments[$0 + 1]) }
    }
    engine = try await AssetSource.engine(for: URL(fileURLWithPath: arguments[1]))
    engine.onFailure = { [weak self] in self?.finish("FAIL engine: \($0)", 1) }
    engine.isMuted = true
    let width = value("--width") ?? 480
    window = NSWindow(contentRect: NSRect(x: 20, y: 90, width: width, height: width * 9 / 16), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = engine.view
    window.ignoresMouseEvents = true
    window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1)
    window.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
    window.orderBack(nil)
    print("engine", type(of: engine!), "duration", engine.duration)

    var waited = CACurrentMediaTime()
    engine.play()
    expect(engine.wantsPlay && engine.isBuffering, "play is accepted while buffering")
    _ = await wait(5) { !self.engine.isBuffering && self.engine.currentTime > 0.05 }
    expect(engine.currentTime > 0.04, String(format: "starts after %.2f s", CACurrentMediaTime() - waited))

    if let seconds = value("--soak") {
      if let speed = value("--speed") { engine.rate = Float(speed) }
      let cpu = processor, start = CACurrentMediaTime(), from = engine.currentTime
      var peak = 0.0
      while CACurrentMediaTime() - start < seconds && !engine.hasEnded {
        let before = engine.statistics
        await pause(1)
        peak = max(peak, footprint)
        let now = engine.statistics
        if now.dropped > before.dropped || now.skips > before.skips {
          print(String(format: "  at %.1f s: dropped %d, shown %d", engine.currentTime, now.dropped - before.dropped, now.shown - before.shown))
        }
      }
      let took = CACurrentMediaTime() - start, s = engine.statistics
      print(String(format: "SOAK %.0f s, media %.1f s, shown %d, dropped %d, skips %d, rebuffers %d, %.1f cores, footprint %.2f GB (peak %.2f), %@",
        took, engine.currentTime - from, s.shown, s.dropped, s.skips, s.rebuffers, (processor - cpu) / took, footprint, peak, s.decoder))
      if let layer = (engine.view as? VideoSurface)?.videoLayer as? AVSampleBufferDisplayLayer {
        let metrics = await layer.sampleBufferRenderer.videoPerformanceMetrics
        if let metrics { print("renderer: frames", metrics.totalNumberOfFrames, "dropped", metrics.numberOfDroppedFrames, "corrupted", metrics.numberOfCorruptedFrames) }
      }
      finish("done", 0)
    }

    let length = engine.duration
    await pause(1.5)
    engine.pause()
    let held = engine.currentTime
    await pause(0.5)
    expect(abs(engine.currentTime - held) < 0.05 && !engine.wantsPlay, "pause holds the time")

    // A pause while buffering must stick.
    engine.play()
    engine.seek(to: length * 0.5, .exact)
    await pause(0.02)
    engine.pause()
    _ = await wait(15) { !self.engine.isBuffering }
    await pause(0.5)
    expect(abs(engine.currentTime - length * 0.5) < 0.05, "pausing during a seek sticks, exact target")

    waited = CACurrentMediaTime()
    engine.seek(to: length * 0.3 + 1.7, .quick)
    _ = await wait(15) { !self.engine.isBuffering }
    expect(abs(engine.currentTime - length * 0.3 - 1.7) < 6, String(format: "quick seek settles in %.2f s", CACurrentMediaTime() - waited))

    let here = engine.currentTime
    engine.seek(to: here + 3, .step)
    _ = await wait(15) { !self.engine.isBuffering }
    let ahead = engine.currentTime
    expect(ahead > here || here + 3 > length, "skipping forward moves forward")
    engine.seek(to: ahead - 3, .step)
    _ = await wait(15) { !self.engine.isBuffering }
    expect(engine.currentTime < ahead, "skipping back moves back")
    engine.seek(to: length, .exact)  // Sound may last longer than the picture.
    _ = await wait(15) { !self.engine.isBuffering }
    expect(!engine.isBuffering, "the very end can be shown")

    // Many small steps, like dragging a slider: the last one wins.
    for i in 0..<30 {
      engine.seek(to: length * 0.2 + Double(i) * 0.01, .exact)
      await pause(0.01)
    }
    engine.play()
    _ = await wait(15) { !self.engine.isBuffering }
    let landed = engine.currentTime
    expect(landed >= length * 0.2 + 0.28 && landed < length * 0.2 + 1, "the last of many seeks wins")
    // Wireless outputs start up to half a second late, and the clock waits for them.
    _ = await wait(2) { self.engine.currentTime > landed + 0.1 }
    let moving = engine.currentTime
    await pause(1)
    expect(abs(engine.currentTime - moving - 1) < 0.15, "plays on after seeking")

    if let surface = engine.view as? VideoSurface, engine is SoftwareEngine {
      engine.seek(to: 0.5, .exact)
      _ = await wait(15) { !self.engine.isBuffering && self.engine.currentTime > 0.6 }
      surface.onVisibility?(false)
      await pause(0.6)
      let shown = engine.statistics.shown, time = engine.currentTime
      await pause(0.5)
      expect(engine.statistics.shown == shown && engine.currentTime > time + 0.4, "out of sight only the sound goes on")
      surface.onVisibility?(true)
      waited = await wait(5) { self.engine.statistics.shown > shown + 10 }
      expect(engine.statistics.shown > shown + 10, String(format: "the picture is back after %.2f s", waited))
    }
    engine.seek(to: 0.5, .exact)  // Room for the next part in short clips.
    _ = await wait(15) { !self.engine.isBuffering && self.engine.currentTime > 0.6 }
    engine.rate = 2
    await pause(1)
    let fast = engine.currentTime
    blockMainThread(0.4)  // A blocked main thread must not look like a seek.
    await pause(0.6)
    let moved = engine.currentTime - fast
    expect(moved > 1.6 && moved < 2.4 && engine.statistics.rebuffers == 0, String(format: "2x survives a blocked main thread, moved %.2f s", moved))
    engine.rate = 1

    engine.seek(to: length - 1, .exact)
    _ = await wait(20) { self.engine.hasEnded }
    expect(engine.hasEnded && !engine.wantsPlay, "stops at the end")
    engine.play()
    _ = await wait(5) { !self.engine.isBuffering && self.engine.currentTime > 0.1 }
    expect(engine.currentTime < 2 && engine.wantsPlay, "play after the end starts over")
    print("statistics", engine.statistics, String(format: "%.2f GB", footprint))
    engine.stop()
    engine = nil
    await pause(1)
    print(String(format: "after stop %.2f GB", footprint))
    finish("ALL PASS", 0)
  }
}

@main struct Main {
  static func main() {
    setvbuf(stdout, nil, _IOLBF, 0)
    MainActor.assumeIsolated {
      let app = NSApplication.shared
      let check = Check()
      app.setActivationPolicy(.accessory)
      app.delegate = check
      withExtendedLifetime(check) { app.run() }
    }
  }
}
