import CoreVideo
import Foundation

/// Swift face of the C decoder. Use from one thread at a time.
final class VideoDecoder {
  enum Failure: Error { case open, gpu, unsupported, memory }
  struct Frame {
    let pts: Microseconds
    let image: CVPixelBuffer
  }
  private let decoder: OpaquePointer
  private var packing: Frame?

  static var defaultThreads: Int { ProcessInfo.processInfo.activeProcessorCount }
  /// Frames decoded at once. At 8K each one costs about 0.35 GB, and three keep an M1 Pro at
  /// one and a half times the speed of 60 fps video.
  static func frameDelay(for size: CGSize) -> Int { size.width * size.height > 20_000_000 ? 3 : 5 }

  init(
    metal: Bool = true, deblock: AV1DeblockMode = AV1DeblockMetal, threads: Int = defaultThreads,
    frameDelay: Int = 4, attachments: [String: Any] = [:]
  ) throws {
    let options = AV1DecoderOptions(
      threads: Int32(threads), frameDelay: Int32(frameDelay), useMetal: metal, deblock: deblock)
    guard let decoder = av1_open(options) else { throw Failure.open }
    self.decoder = decoder
    av1_set_container_attachments(decoder, attachments as CFDictionary)
  }
  deinit { av1_close(decoder) }

  var metalRows: Int { Int(av1_metal_rows(decoder)) }
  var metalPredictions: Int { Int(av1_metal_predictions(decoder)) }

  /// Produce pictures of half the width and height, starting with the next startFrame.
  func setHalfSize(_ half: Bool) { av1_set_half_size(decoder, half) }

  /// Trade a little latency for less power.
  func setUnhurried(_ on: Bool) { av1_set_unhurried(decoder, on) }

  /// Start over at a keyframe. Threads, pipelines and picture memory are kept.
  func flush() {
    packing = nil
    av1_flush(decoder)
  }

  /// Leave out frames that no other frame references.
  func skipUnreferenced(_ skip: Bool) { av1_set_skip_unreferenced(decoder, skip) }

  /// Returns false when the packet is damaged. Decoding can go on with the next one.
  func send(_ packet: VideoPacket) throws -> Bool {
    try accept(av1_send(decoder, packet.data, packet.pts)) != AV1ResultBadData
  }

  enum Output {
    case frame(Microseconds)
    case empty
    case damaged
  }
  func receive(drain: Bool = false) throws -> Output {
    var pts: Int64 = 0
    switch try accept(av1_receive(decoder, drain, &pts)) {
    case AV1ResultFrame: return .frame(pts)
    case AV1ResultBadData: return .damaged
    default: return .empty
    }
  }

  /// Begin converting the received frame. The GPU works while the caller decodes on, so collect
  /// the previous frame with finishFrame() first.
  func startFrame(_ pts: Microseconds) throws {
    precondition(packing == nil)
    guard let image = av1_copy_frame(decoder) else { throw Failure.memory }
    packing = Frame(pts: pts, image: image)
  }
  func finishFrame() throws -> Frame? {
    guard let frame = packing else { return nil }
    packing = nil
    _ = try accept(av1_finish_frame(decoder))
    return frame
  }

  private func accept(_ result: AV1Result) throws -> AV1Result {
    switch result {
    case AV1ResultGPUFailed: throw Failure.gpu
    case AV1ResultUnsupported: throw Failure.unsupported
    case AV1ResultNoMemory: throw Failure.memory
    default: return result
    }
  }
}
