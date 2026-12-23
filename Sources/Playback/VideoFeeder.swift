import AVFoundation
import os

private let log = Logger(subsystem: "local.av1play.player", category: "video")

/// Reads, decodes and enqueues video on its own thread. The main thread only posts the newest
/// request; whatever was running notices and gives way.
final class VideoFeeder: @unchecked Sendable {
  enum Event {
    case picture(Microseconds)  // the first picture after a seek is on screen
    case ready  // enough is queued for the clock to run
    case finished  // the last frame is queued
    case starved  // the decoder was lost: seek again from the current time
    case failed(String)
  }

  private struct Request {
    let generation: Int
    let target: Microseconds
    let joinsClock: Bool  // The clock is running: show the first picture when it is due, not at once.
  }
  private struct Superseded: Error {}

  private let source: MediaSource
  private let renderer: AVSampleBufferVideoRenderer
  private let timebase: CMTimebase
  private let report: @Sendable (Int, Event) -> Void

  // Guarded by `condition`.
  private let condition = NSCondition()
  private var request: Request?
  private var generation = 0
  private var clockGeneration = -1  // the clock shows this request's time
  private var closed = false
  private var halfSize = false
  private var counters = PlaybackStatistics()

  // Used by the decoding thread only.
  private var decoder: VideoDecoder?
  private var useMetal = true
  private var queued: [Microseconds] = []
  private var capacity = 8
  private var frameTime = 1.0 / 60
  private var format: CMVideoFormatDescription?

  init(
    source: MediaSource, renderer: AVSampleBufferVideoRenderer, timebase: CMTimebase,
    report: @escaping @Sendable (Int, Event) -> Void
  ) {
    self.source = source
    self.renderer = renderer
    self.timebase = timebase
    self.report = report
    if source.video.frameRate > 1 { frameTime = 1 / source.video.frameRate }
    let thread = Thread { [self] in run() }  // Ends in close().
    thread.name = "AV1 decoding"
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  // MARK: Main thread

  func start(_ generation: Int, at target: Microseconds, joinsClock: Bool = false) {
    condition.withLock {
      self.generation = generation
      request = Request(generation: generation, target: target, joinsClock: joinsClock)
      condition.broadcast()
    }
  }
  /// Stop decoding until the next start(). The last picture stays.
  func rest() {
    condition.withLock {
      generation = -1
      request = nil
      condition.broadcast()
    }
  }
  /// Call after starting, stopping or changing the speed of the clock.
  func clockChanged(_ generation: Int) {
    condition.withLock {
      clockGeneration = generation
      condition.broadcast()
    }
  }
  /// Whether pictures of half the width and height are all the screen can show.
  func setHalfSize(_ half: Bool) { condition.withLock { halfSize = half } }
  func close() {
    condition.withLock {
      closed = true
      condition.broadcast()
    }
  }
  var statistics: PlaybackStatistics { condition.withLock { counters } }

  // MARK: Decoding thread

  private func run() {
    while true {
      let next: Request? = condition.withLock {
        while request == nil && !closed { condition.wait() }
        defer { request = nil }
        return closed ? nil : request
      }
      guard let next else { break }
      do {
        try autoreleasepool { try play(next) }
      } catch is Superseded {
      } catch VideoDecoder.Failure.gpu {
        log.error("GPU work failed, continuing on the CPU")
        useMetal = false
        decoder = nil
        report(next.generation, .starved)
      } catch {
        log.error("Playback failed: \(String(describing: error), privacy: .public)")
        decoder = nil
        report(next.generation, .failed(Self.message(error)))
      }
    }
    decoder = nil
  }

  private static func message(_ error: Error) -> String {
    switch error {
    case VideoDecoder.Failure.unsupported: return "这条 AV1 使用 4:4:4 或 12 位格式，目前只支持 8 位和 10 位的 4:2:0。"
    case VideoDecoder.Failure.memory: return "内存不足，无法继续解码。"
    case VideoDecoder.Failure.open: return "无法启动 AV1 解码器。"
    default: return error.localizedDescription
    }
  }

  private func check(_ request: Request) throws {
    // A new request may carry the same generation, after a rest.
    if condition.withLock({ closed || self.request != nil || generation != request.generation }) { throw Superseded() }
  }

  private func play(_ request: Request) throws {
    if let decoder {
      decoder.flush()
    } else {
      decoder = try VideoDecoder(
        metal: useMetal, frameDelay: VideoDecoder.frameDelay(for: source.video.size),
        attachments: source.video.attachments)
    }
    let decoder = decoder!
    renderer.flush()  // Drops waiting frames but leaves the picture on screen.
    queued.removeAll()
    condition.withLock { counters.decoder = useMetal ? "dav1d + Metal" : "dav1d" }

    var target = request.target
    var reader = try source.videoPackets(from: target.seconds)
    var next = try reader.next()
    var showFrom = Microseconds.min
    var announced = false, first = true, damaged = 0
    var behind = false  // until the queue has filled up again
    var late = false  // once since the last seek: this film leaves no time to spare

    func deliver() throws {
      guard let frame = try decoder.finishFrame() else { return }
      try waitForRoom(request, announced: &announced)
      try autoreleasepool { try enqueue(frame, immediately: first && !request.joinsClock) }
      if first {
        first = false
        report(request.generation, .picture(frame.pts))
      }
      if !announced && queued.count * 4 >= capacity * 3 {
        announced = true
        report(request.generation, .ready)
      }
    }

    while true {
      try check(request)
      let packet = next
      if let packet {
        next = try autoreleasepool { try reader.next() }
        // The picture for `target` is the last one that starts at or before it.
        let early = next.map { $0.pts <= target } ?? false
        if early { showFrom = next!.pts }
        decoder.skipUnreferenced(early || behind)
        if try !decoder.send(packet) { damaged += 1 }
      }
      receiving: while true {
        switch try decoder.receive(drain: packet == nil) {
        case .frame(let pts):
          try check(request)
          if pts < showFrom { continue }
          damaged = 0
          try deliver()
          // The renderer usually has enough before our own limit is reached.
          let plenty = !renderer.isReadyForMoreMediaData || ahead(request) * 4 >= capacity * 3
          decoder.setUnhurried(plenty && announced && !late && timebase.rate <= 1)
          if let lag = lag(of: pts, request) {
            // At normal speed a hiccup is caught up by decoding. Above it there is no headroom for
            // that. Either way sound goes on, and a lost picture rejoins at a keyframe.
            if lag > (timebase.rate > 1 ? 0.2 : 1), let ahead = keyframe(after: request) {
              target = ahead
              decoder.flush()
              reader = try source.videoPackets(from: target.seconds)
              next = try reader.next()
              showFrom = target
              behind = false
              condition.withLock { counters.skips += 1 }
              break receiving
            }
            if lag > 0 { (behind, late) = (true, true) }
            // Skip converting frames nobody will see, but never let the picture freeze.
            if lag > frameTime, let last = queued.last, (pts - last).seconds < 0.2 {
              condition.withLock { counters.dropped += 1 }
              continue
            }
            if behind && ahead(request) * 2 > capacity { behind = false }
          }
          decoder.setHalfSize(condition.withLock { halfSize })
          try decoder.startFrame(pts)
          if first { try deliver() }
        case .damaged:
          // Frames that refer to a lost one fail too, until the next keyframe.
          damaged += 1
          if damaged > 900 { throw MediaError("文件已损坏，无法解码。") }
        case .empty: break receiving
        }
      }
      if packet == nil {
        try deliver()
        if first { throw MediaError("没有找到可以显示的画面。") }
        if !announced { report(request.generation, .ready) }
        report(request.generation, .finished)
        return
      }
    }
  }

  /// Clock time, or nil until the clock belongs to this request.
  private func now(_ request: Request) -> (time: Double, rate: Double)? {
    guard condition.withLock({ clockGeneration == request.generation }) else { return nil }
    return (timebase.time.seconds, timebase.rate)
  }
  /// The first keyframe that can still be decoded in time.
  private func keyframe(after request: Request) -> Microseconds? {
    guard let now = now(request) else { return nil }
    let earliest = Microseconds(seconds: now.time + 0.25 * max(1, now.rate))
    return source.keyframes.first { $0 >= earliest }
  }
  private func lag(of pts: Microseconds, _ request: Request) -> Double? {
    guard let now = now(request), now.rate > 0 else { return nil }
    return now.time - pts.seconds
  }
  private func ahead(_ request: Request) -> Int {
    guard let now = now(request) else { return queued.count }
    while let first = queued.first, first.seconds < now.time, queued.count > 1 { queued.removeFirst() }
    return queued.count
  }

  private func waitForRoom(_ request: Request, announced: inout Bool) throws {
    while true {
      try check(request)
      let room = ahead(request) < capacity
      if room && renderer.isReadyForMoreMediaData { return }
      if !announced {  // The renderer is content with less than we planned to queue.
        announced = true
        report(request.generation, .ready)
      }
      if renderer.status == .failed { throw renderer.error ?? MediaError("无法显示视频。") }
      let clock = now(request)
      condition.withLock {
        guard !closed && generation == request.generation else { return }
        if let clock, clock.rate > 0 {
          // Sleep until the oldest waiting frame is due.
          let due = room ? 0.004 : (queued.dropFirst().first?.seconds ?? 0) - clock.time
          _ = condition.wait(until: Date(timeIntervalSinceNow: min(0.1, max(0.002, due / clock.rate))))
        } else {
          _ = condition.wait(until: Date(timeIntervalSinceNow: room ? 0.01 : 0.5))
        }
      }
    }
  }

  private func enqueue(_ frame: VideoDecoder.Frame, immediately: Bool) throws {
    if format == nil || !CMVideoFormatDescriptionMatchesImageBuffer(format!, imageBuffer: frame.image) {
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: frame.image, formatDescriptionOut: &format)
      // Up to 0.4 s of pictures, within a fixed memory budget.
      let bytes = max(1, CVPixelBufferGetDataSize(frame.image))
      capacity = min(max(Int(0.4 / frameTime), 6), max(7, 300_000_000 / bytes), 40)
    }
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: frame.pts.time, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard let format,
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: frame.image, formatDescription: format, sampleTiming: &timing,
        sampleBufferOut: &sample) == noErr, let sample
    else { throw MediaError("无法显示视频。") }
    if immediately,
      let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary]
    {
      list.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
    }
    renderer.enqueue(sample)
    queued.append(frame.pts)
    condition.withLock { counters.shown += 1 }
  }
}
