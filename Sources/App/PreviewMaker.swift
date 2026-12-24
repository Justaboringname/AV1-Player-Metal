import AVFoundation

/// Makes the copies that play in the library and feed the slider. Any Mac decodes them in hardware;
/// the film itself would keep several cores busy.
enum PreviewMaker {
  /// The whole film, small, for the slider. Takes a minute or two for a 4K film.
  static func preview(of film: Film, from video: URL, to target: URL) async throws {
    try await convert(video, to: target, seconds: film.duration, output: [
      "-vf", "fps=30,\(fit(1280, 720))", "-c:v", "h264_videotoolbox", "-b:v", "2500k", "-g", "30",
    ])
  }
  /// Half a minute from inside the film for the backdrop, as sharp as a 4K screen can show. HDR stays
  /// HDR. Takes about a minute for an 8K film, and up to 95 MB of disk space.
  static func scene(of film: Film, from video: URL, to target: URL) async throws {
    let start = film.duration * 0.2, length = min(30, film.duration - start)
    let shrink = min(1, 3840 / Double(max(film.width, film.height, 1)))
    let pixels = Double(film.width * film.height) * shrink * shrink * min(max(film.frameRate, 24), 60)
    let bits = Int(min(25_000_000, max(4_000_000, pixels * 0.05)))
    let depth = film.dynamicRange == "SDR" ? ["-pix_fmt", "yuv420p"] : ["-pix_fmt", "p010le", "-profile:v", "main10"]
    try await convert(video, to: target, seconds: length, input: ["-ss", "\(start)", "-t", "\(length)"], output: [
      "-vf", fit(3840, 3840), "-fpsmax", "60", "-c:v", "hevc_videotoolbox", "-tag:v", "hvc1", "-b:v", "\(bits)", "-g", "60",
    ] + depth)
  }
  /// Never makes a picture larger than it is.
  private static func fit(_ width: Int, _ height: Int) -> String {
    "scale=w='min(\(width),iw)':h='min(\(height),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
  }

  /// Ends early when the calling task is cancelled.
  private static func convert(_ film: URL, to target: URL, seconds: Double, input: [String] = [], output: [String]) async throws {
    guard let ffmpeg = YouTube.find("ffmpeg") else { throw MediaError("没有找到 ffmpeg。") }
    let files = FileManager.default, folder = target.deletingLastPathComponent()
    for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    where file.lastPathComponent.hasPrefix("part-preview") {
      try? files.removeItem(at: file)  // From a session that ended in the middle.
    }
    let part = folder.appending(path: "part-preview-\(UUID().uuidString).mp4")
    defer { try? files.removeItem(at: part) }

    // The shell ends ffmpeg as soon as our end of its input closes, which also happens when this
    // app crashes or is killed.
    let process = Process(), lifeline = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c",
      """
      exec 3<&0; "$@" </dev/null & job=$!
      { read -r _ <&3; kill $job; } 2>/dev/null & watch=$!
      wait $job; result=$?; kill $watch 2>/dev/null; exit $result
      """, "sh", ffmpeg.path,
      "-nostdin", "-v", "error", "-y", "-threads", "4",
    ] + input + ["-i", film.path, "-map", "0:v:0", "-an"] + output + ["-movflags", "+faststart", part.path]
    process.qualityOfService = .utility
    process.standardInput = lifeline
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let status = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32, Error>) in
        process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
        do { try process.run() } catch {
          process.terminationHandler = nil
          done.resume(throwing: error)
        }
      }
    } onCancel: {
      try? lifeline.fileHandleForWriting.close()
    }
    try? lifeline.fileHandleForWriting.close()
    try Task.checkCancellation()
    let made = (try? await AVURLAsset(url: part).load(.duration).seconds) ?? 0
    guard status == 0, made > max(seconds - 2, seconds / 2) else { throw MediaError("无法生成预览。") }
    try files.moveItem(at: part, to: target)
  }
}
