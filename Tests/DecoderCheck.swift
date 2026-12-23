import AVFoundation
import CryptoKit

// Decodes the start of a clip in several configurations and compares every visible sample.
// usage: DecoderCheck CLIP [FRAMES] [--print]      or: DecoderCheck CLIP --bench SECONDS FRAMES

/// Hash only visible bytes: Core Video may pad each row.
func digest(_ image: CVPixelBuffer) -> String {
  CVPixelBufferLockBaseAddress(image, .readOnly)
  defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
  let deep = CVPixelBufferGetBytesPerRowOfPlane(image, 0) >= CVPixelBufferGetWidth(image) * 2
  // Six luma bands and two chroma bands, hashed in parallel.
  var bands = [Data](repeating: Data(), count: 8)
  let lock = NSLock()
  DispatchQueue.concurrentPerform(iterations: 8) { i in
    let plane = i < 6 ? 0 : 1, parts = i < 6 ? 6 : 2, part = i < 6 ? i : i - 6
    let height = CVPixelBufferGetHeightOfPlane(image, plane)
    let width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane + 1) * (deep ? 2 : 1)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
    let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!
    var hash = SHA256()
    for y in part * height / parts..<(part + 1) * height / parts {
      hash.update(bufferPointer: UnsafeRawBufferPointer(start: base + y * stride, count: width))
    }
    let result = Data(hash.finalize())
    lock.withLock { bands[i] = result }
  }
  return SHA256.hash(data: bands.reduce(Data(), +)).map { String(format: "%02x", $0) }.joined()
}

struct Line: Equatable {
  let pts: Microseconds
  let hash: String
}

/// Decodes until `limit` frames were seen. Frames before `showFrom` are skipped when unreferenced.
func run(
  _ source: MediaSource, _ decoder: VideoDecoder, limit: Int, showFrom: Microseconds = .min,
  convert: (CVPixelBuffer) -> CVPixelBuffer = { $0 }
) throws -> [Line] {
  var lines = [Line]()
  func collect() throws {
    if let frame = try decoder.finishFrame() { lines.append(Line(pts: frame.pts, hash: digest(convert(frame.image)))) }
  }
  let packets = try source.videoPackets(from: 0)
  while lines.count < limit {
    let packet: VideoPacket? = try autoreleasepool { try packets.next() }
    if let packet {
      decoder.skipUnreferenced(packet.pts < showFrom)
      guard try decoder.send(packet) else { throw MediaError("Damaged packet at \(packet.pts)") }
    }
    receiving: while lines.count < limit {
      switch try decoder.receive(drain: packet == nil) {
      case .frame(let pts):
        try collect()
        if pts >= showFrom { try decoder.startFrame(pts) }
      case .damaged: throw MediaError("Decoder rejected data")
      case .empty: break receiving
      }
    }
    if packet == nil { break }
  }
  if lines.count < limit { try collect() }
  return lines
}

/// Half the width and height, written as plainly as possible, to check the decoder's own versions.
func halved(_ image: CVPixelBuffer) -> CVPixelBuffer {
  let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
  var made: CVPixelBuffer?
  CVPixelBufferCreate(nil, w / 2, h / 2, CVPixelBufferGetPixelFormatType(image), nil, &made)
  let out = made!, deep = CVPixelBufferGetBytesPerRowOfPlane(image, 0) >= w * 2
  let siting = CVBufferCopyAttachment(image, kCVImageBufferChromaLocationTopFieldKey, nil) as? String
  let onFirstRow = siting == kCVImageBufferChromaLocation_TopLeft as String
  CVPixelBufferLockBaseAddress(image, .readOnly)
  CVPixelBufferLockBaseAddress(out, [])
  func scale<T: FixedWidthInteger>(_: T.Type, shift: Int) {
    for plane in 0..<2 {
      let from = CVPixelBufferGetBaseAddressOfPlane(image, plane)!, to = CVPixelBufferGetBaseAddressOfPlane(out, plane)!
      let fromStride = CVPixelBufferGetBytesPerRowOfPlane(image, plane), toStride = CVPixelBufferGetBytesPerRowOfPlane(out, plane)
      let lastX = CVPixelBufferGetWidthOfPlane(image, plane) - 1, lastY = CVPixelBufferGetHeightOfPlane(image, plane) - 1
      let columns = CVPixelBufferGetWidthOfPlane(out, plane), channels = plane + 1
      DispatchQueue.concurrentPerform(iterations: CVPixelBufferGetHeightOfPlane(out, plane)) { y in
        let row = (to + y * toStride).assumingMemoryBound(to: T.self)
        for x in 0..<columns {
          for c in 0..<channels {
            var sum = 0, weights = 0
            for dy in -1...1 {
              for dx in -1...1 {
                let wx = plane == 0 ? [0, 1, 1][dx + 1] : [1, 4, 3][dx + 1]
                let wy = plane == 0 ? [0, 1, 1][dy + 1] : onFirstRow ? [1, 4, 3][dy + 1] : [0, 1, 1][dy + 1]
                let line = (from + min(max(2 * y + dy, 0), lastY) * fromStride).assumingMemoryBound(to: T.self)
                sum += wx * wy * (Int(line[min(max(2 * x + dx, 0), lastX) * channels + c]) >> shift)
                weights += wx * wy
              }
            }
            row[x * channels + c] = T(((sum + weights / 2) / weights) << shift)
          }
        }
      }
    }
  }
  if deep { scale(UInt16.self, shift: 6) } else { scale(UInt8.self, shift: 0) }
  CVPixelBufferUnlockBaseAddress(out, [])
  CVPixelBufferUnlockBaseAddress(image, .readOnly)
  return out
}

func fail(_ text: String) -> Never {
  print("FAIL", text)
  exit(1)
}

@main struct DecoderCheck {
  static func main() async throws {
    setvbuf(stdout, nil, _IOLBF, 0)
    let arguments = CommandLine.arguments
    guard arguments.count > 1 else { fail("usage: DecoderCheck CLIP [FRAMES] [--print]") }
    let source = try await openForDecoding(URL(fileURLWithPath: arguments[1]))
    if let i = arguments.firstIndex(of: "--bench") {
      return try bench(source, from: Double(arguments[i + 1])!, frames: Int(arguments[i + 2])!)
    }
    for key in source.keyframes {
      guard try (source.videoPackets(from: key.seconds).next() as VideoPacket?)?.pts == key else { fail("reading does not start at the keyframe \(key)") }
    }
    func times(from start: Double) throws -> [Microseconds] {
      let reader = try source.videoPackets(from: start)
      var result = [Microseconds]()
      while let packet: VideoPacket = try reader.next() { result.append(packet.pts) }
      return result
    }
    guard let last = source.keyframes.last, try times(from: source.duration) == times(from: last.seconds)
    else { fail("samples are missing when reading starts between keyframes") }
    print("PASS \(source.keyframes.count) keyframes can be read directly")
    if arguments.contains("--keyframes") { return }
    let count = arguments.count > 2 ? Int(arguments[2]) ?? 360 : 360

    let cpu = try run(source, VideoDecoder(metal: false), limit: count)
    guard !cpu.isEmpty else { fail("no frames") }
    if arguments.contains("--print") { cpu.forEach { print($0.pts, $0.hash) } }

    // An 8K decoder holds more than 2 GB. Let go of each one before the next is made.
    func mixedRows() throws -> Int {
      let mixed = try VideoDecoder(metal: true, deblock: AV1DeblockAlternate)
      guard try run(source, mixed, limit: count) == cpu else { fail("mixed deblocking differs from the CPU") }
      return mixed.metalRows
    }
    func compareMetal() throws {
      let half = try mixedRows(), metal = try VideoDecoder(metal: true)
      guard try run(source, metal, limit: count) == cpu else { fail("Metal deblocking differs from the CPU") }
      print("PASS \(cpu.count) frames match on CPU, Metal (\(metal.metalRows) rows, \(metal.metalPredictions) predictions) and mixed (\(half) rows)")
      if arguments.contains("--require-metal") && (metal.metalRows == 0 || half == 0 || metal.metalPredictions == 0) {
        fail("no eligible Metal rows in this clip")
      }
      metal.flush()
      let middle = cpu.count / 2
      guard try run(source, metal, limit: count - middle, showFrom: cpu[middle].pts) == Array(cpu[middle...])
      else { fail("a reused decoder that skips unreferenced frames differs") }
      print("PASS reusing the decoder and skipping unreferenced frames changes nothing")
    }
    try compareMetal()

    if Int(source.video.size.width) % 2 == 0, Int(source.video.size.height) % 2 == 0 {
      let few = min(12, count), wanted = try run(source, VideoDecoder(metal: false), limit: few, convert: halved)
      for useMetal in [false, true] {
        let decoder = try VideoDecoder(metal: useMetal)
        decoder.setHalfSize(true)
        guard try run(source, decoder, limit: few) == wanted else { fail("half-size pictures are wrong \(useMetal ? "with" : "without") Metal") }
      }
      print("PASS half-size pictures")
    }

    // Two decoders at once, on different settings.
    let results = try await withThrowingTaskGroup(of: [Line].self) { group in
      for mode in [AV1DeblockMetal, AV1DeblockCPU] {
        group.addTask { try run(source, VideoDecoder(metal: true, deblock: mode, frameDelay: 2), limit: min(60, count)) }
      }
      return try await group.reduce(into: [[Line]]()) { $0.append($1) }
    }
    guard results.allSatisfy({ $0 == Array(cpu.prefix(60)) }) else { fail("concurrent decoders interfere") }
    print("PASS two decoders side by side")
  }

  static func openForDecoding(_ url: URL) async throws -> MediaSource {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { fail("no video track") }
    return try await AssetSource(asset: asset, videoTrack: track)
  }

  /// Seek, then decode as fast as possible while holding as many frames as the player buffers.
  static func bench(_ source: MediaSource, from start: Double, frames: Int) throws {
    let settings = ProcessInfo.processInfo.environment["BENCH"] ?? "10x8x20"  // threads x delay x held
    for item in settings.split(separator: " ") {
      let numbers = item.split(separator: "x").map { Int($0)! }
      let mode = AV1DeblockMode(UInt32(numbers.count > 3 ? numbers[3] : 1))
      let decoder = try VideoDecoder(deblock: mode, threads: numbers[0], frameDelay: numbers[1])
      var usage = rusage()
      func cpu() -> Double {
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
      }
      var cpuStart = 0.0
      let target = Microseconds(seconds: start), began = CACurrentMediaTime()
      let packets = try source.videoPackets(from: start)
      var held = [VideoDecoder.Frame](), shown = 0, first = 0.0
      while shown < frames, let packet = try autoreleasepool(invoking: { try packets.next() as VideoPacket? }) {
        decoder.skipUnreferenced(packet.pts < target - 20_000)
        _ = try decoder.send(packet)
        while case .frame(let pts) = try decoder.receive() {
          if pts < target { continue }
          if let done = try decoder.finishFrame() {
            if shown == 0 { first = CACurrentMediaTime() - began; cpuStart = cpu() }
            shown += 1
            held.append(done)
            if held.count > numbers[2] { held.removeFirst() }
          }
          try decoder.startFrame(pts)
        }
      }
      let total = CACurrentMediaTime() - began
      var info = task_vm_info_data_t()
      var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
      _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
      }
      print(String(format: "%@  first frame %.2f s  then %.1f fps  %.1f cores, %.0f cpu-ms/frame  footprint %.2f GB", String(item), first,
        Double(shown) / (total - first), (cpu() - cpuStart) / (total - first), (cpu() - cpuStart) * 1000 / Double(shown), Double(info.phys_footprint) / 1e9))
    }
  }
}
