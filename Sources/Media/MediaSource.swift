import AVFoundation

/// Media timestamps are whole microseconds everywhere outside Core Media.
typealias Microseconds = Int64

extension Microseconds {
  init(_ time: CMTime) { self = time.convertScale(1_000_000, method: .default).value }
  init(seconds: Double) { self = Int64((seconds * 1e6).rounded()) }
  var time: CMTime { CMTime(value: self, timescale: 1_000_000) }
  var seconds: Double { Double(self) / 1e6 }
}

struct VideoPacket {
  let pts: Microseconds
  let data: CMBlockBuffer
}

/// Compressed video in decoding order, which for AV1 is also presentation order.
protocol VideoPacketReader: AnyObject {
  func next() throws -> VideoPacket?
}

/// Decoded audio, ready for a renderer.
protocol AudioBufferReader: AnyObject {
  func next() throws -> CMSampleBuffer?
}

struct VideoDescription {
  /// Coded size, before rotation and pixel aspect ratio.
  var size = CGSize.zero
  /// Average rate. Only used to size buffers: real timing comes from timestamps.
  var frameRate = 0.0
  /// Rotation from the container, as in AVAssetTrack.preferredTransform.
  var transform = CGAffineTransform.identity
  /// Core Video attachments: color, HDR10 metadata, pixel aspect ratio, clean aperture.
  var attachments: [String: Any] = [:]
}

/// One opened file. Readers are independent, so video and audio can be read on different threads.
protocol MediaSource: AnyObject {
  var duration: Double { get }
  var video: VideoDescription { get }
  var hasAudio: Bool { get }
  /// Something the user should know, such as an audio track that cannot be decoded.
  var notice: String? { get }
  /// Start times of all keyframes, ascending. Empty until known.
  var keyframes: [Microseconds] { get }
  /// Starts at the last keyframe at or before `time`.
  func videoPackets(from time: Double) throws -> VideoPacketReader
  /// Starts at `time`. Returns nil when there is no playable audio.
  func audioBuffers(from time: Double) throws -> AudioBufferReader?
}

struct MediaError: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}
