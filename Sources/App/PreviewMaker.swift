import AVFoundation

/// Makes the small H.264 copy that plays in the library and feeds the slider, for films that came
/// without one. Any Mac decodes it in hardware; the film itself would keep several cores busy.
/// Takes a minute or two for a 4K film.
enum PreviewMaker {
  /// Ends early when the calling task is cancelled.
  static func make(from film: URL, to target: URL) async throws {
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
      "-nostdin", "-v", "error", "-y", "-threads", "4", "-i", film.path, "-map", "0:v:0", "-an",
      "-vf", "fps=30,scale=1280:720:force_original_aspect_ratio=decrease:force_divisible_by=2",
      "-c:v", "h264_videotoolbox", "-b:v", "2500k", "-g", "30", "-movflags", "+faststart", part.path,
    ]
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
    let wanted = try await AVURLAsset(url: film).load(.duration).seconds
    let made = (try? await AVURLAsset(url: part).load(.duration).seconds) ?? 0
    guard status == 0, made > wanted - 2 else { throw MediaError("无法生成预览。") }
    try files.moveItem(at: part, to: target)
  }
}
