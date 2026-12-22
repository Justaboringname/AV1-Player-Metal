import AVFoundation

/// MP4, MOV and M4V through AVFoundation.
final class AssetSource: MediaSource {
  let duration: Double
  let video: VideoDescription
  let notice: String? = nil
  var hasAudio: Bool { audioTrack != nil }
  let keyframes: [Microseconds]
  private let asset: AVURLAsset
  private let videoTrack: AVAssetTrack
  private let audioTrack: AVAssetTrack?
  private let lastFrame: Double

  init(asset: AVURLAsset, videoTrack: AVAssetTrack) async throws {
    self.asset = asset
    self.videoTrack = videoTrack
    let (formats, size, rate, transform) = try await videoTrack.load(
      .formatDescriptions, .naturalSize, .nominalFrameRate, .preferredTransform)
    var description = VideoDescription(size: size, frameRate: Double(rate), transform: transform)
    if let format = formats.first {
      let coded = CMVideoFormatDescriptionGetDimensions(format)
      description.size = CGSize(width: Int(coded.width), height: Int(coded.height))
      let extensions = CMFormatDescriptionGetExtensions(format) as? [String: Any] ?? [:]
      let wanted: [CFString] = [
        kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey,
        kCVImageBufferYCbCrMatrixKey, kCVImageBufferChromaLocationTopFieldKey,
        kCVImageBufferMasteringDisplayColorVolumeKey, kCVImageBufferContentLightLevelInfoKey,
        kCVImageBufferPixelAspectRatioKey, kCVImageBufferCleanApertureKey,
      ]
      // Format description extensions and pixel buffer attachments share their key strings.
      description.attachments = extensions.filter { wanted.contains($0.key as CFString) }
    }
    video = description
    duration = try await asset.load(.duration).seconds
    let range = try await videoTrack.load(.timeRange)
    lastFrame = max(range.start.seconds, range.end.seconds - 0.5 / max(Double(rate), 1))
    var playable: AVAssetTrack?
    for track in try await asset.loadTracks(withMediaType: .audio) where playable == nil {
      if try await track.load(.isDecodable) { playable = track }
    }
    audioTrack = playable
    keyframes = try await videoTrack.load(.canProvideSampleCursors) ? Self.findKeyframes(videoTrack) : []
  }

  /// Walks the sample table. No media data is read.
  private static func findKeyframes(_ track: AVAssetTrack) -> [Microseconds] {
    guard let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder()
    else { return [] }
    var result = [Microseconds]()
    repeat {
      if cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue {
        result.append(Microseconds(cursor.presentationTimeStamp))
      }
    } while cursor.stepInDecodeOrder(byCount: 1) == 1
    return result
  }

  /// Opens a file with the engine that suits it.
  @MainActor
  static func engine(for url: URL) async throws -> PlaybackEngine {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
      throw MediaError("没有找到视频轨道。")
    }
    let (formats, decodable) = try await track.load(.formatDescriptions, .isDecodable)
    let (playable, duration) = try await asset.load(.isPlayable, .duration)
    if decodable && playable { return SystemEngine(asset: asset, duration: duration.seconds) }
    guard formats.contains(where: { $0.mediaSubType.rawValue == kCMVideoCodecType_AV1 }) else {
      throw MediaError("macOS 不能解码这个视频。")
    }
    return SoftwareEngine(source: try await AssetSource(asset: asset, videoTrack: track))
  }

  func videoPackets(from time: Double) throws -> VideoPacketReader {
    // Sound often ends later than the picture. Reading from there would find no frame at all.
    let time = min(time, lastFrame)
    // Between the keyframe and the start of its range, AVAssetReader leaves out samples the file
    // calls disposable. ffmpeg says that of packets that also carry hidden reference frames, so
    // start the range at the keyframe.
    let wanted = Microseconds(seconds: time)
    let keyframe = keyframes.last { $0 <= wanted }
    return try Reader(asset, videoTrack, settings: nil, from: keyframe?.seconds ?? time)
  }

  func audioBuffers(from time: Double) throws -> AudioBufferReader? {
    guard let audioTrack else { return nil }
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
      AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
      AVLinearPCMIsBigEndianKey: false,
    ]
    return try Reader(asset, audioTrack, settings: settings, from: time)
  }

  private final class Reader: VideoPacketReader, AudioBufferReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(_ asset: AVAsset, _ track: AVAssetTrack, settings: [String: Any]?, from time: Double) throws {
      reader = try AVAssetReader(asset: asset)
      output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
      output.alwaysCopiesSampleData = false
      reader.add(output)
      // Compressed output starts at the preceding sync sample by itself.
      // Keyframe times are rounded to microseconds. One more keeps the start from falling just
      // before the keyframe, which would mean decoding the whole group of frames before it.
      reader.timeRange = CMTimeRange(start: (Microseconds(seconds: time) + 1).time, end: .positiveInfinity)
      guard reader.startReading() else { throw reader.error ?? MediaError("无法读取文件。") }
    }
    deinit { reader.cancelReading() }

    func next() throws -> CMSampleBuffer? {
      if let buffer = output.copyNextSampleBuffer() { return buffer }
      if reader.status == .failed { throw reader.error ?? MediaError("读取文件时出错。") }
      return nil
    }
    func next() throws -> VideoPacket? {
      while let buffer: CMSampleBuffer = try next() {
        if let data = buffer.dataBuffer, buffer.totalSampleSize > 0 {
          return VideoPacket(pts: Microseconds(buffer.presentationTimeStamp), data: data)
        }
      }
      return nil
    }
  }
}
