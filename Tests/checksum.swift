import AVFoundation

// Hash only active P010 samples after Metal has finished writing them.
guard CommandLine.arguments.count == 3, let mode = Int32(CommandLine.arguments[2]) else { exit(1) }
let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
guard let track = asset.tracks(withMediaType: .video).first,
  track.formatDescriptions.contains(where: {
    CMFormatDescriptionGetMediaSubType($0 as! CMFormatDescription) == kCMVideoCodecType_AV1
  })
else {
  print("Expected an AV1 video track")
  exit(1)
}
let reader = try AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
out.alwaysCopiesSampleData = false
reader.add(out)
guard reader.startReading() else { exit(2) }
set_gpu_mode(mode)
guard let d = decoder_open(8, 18) else { exit(2) }
defer { decoder_free(d) }
var previous: CVPixelBuffer?
var pts: Int64 = 0
func publish() {
  guard let image = previous else { return }
  guard complete_pixels(d) == 1 else { exit(3) }
  check_p010(image, pts)
  previous = nil
}
var frames = 0
while frames < 360 {
  let input = autoreleasepool { () -> Bool in
    guard let b = out.copyNextSampleBuffer() else { return false }
    if let block = b.dataBuffer, b.totalSampleSize > 0 {
      let time = b.presentationTimeStamp.convertScale(60000, method: .default).value
      guard feed(d, block, time) == 0 else { exit(4) }
    }
    return true
  }
  if !input { finish_input(d) }
  while frames < 360 {
    var stamp: Int64 = 0
    let result = receive(d, &stamp)
    if result == 0 { break }
    guard result > 0 else { exit(5) }
    publish()
    autoreleasepool {
      guard let next = frame(d) else { exit(6) }
      previous = next
      pts = stamp
    }
    frames += 1
  }
  if !input { break }
}
publish()
guard reader.status != .failed && frames > 0 else { exit(7) }
print("Frames", frames, "Metal rows", metal_rows())
