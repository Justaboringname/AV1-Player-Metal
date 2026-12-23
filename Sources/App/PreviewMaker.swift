import Foundation

/// Makes the small H.264 copy that plays in the library and feeds the slider, for films that came
/// without one. Any Mac decodes it in hardware; the film itself would keep several cores busy.
enum PreviewMaker {
  static func make(from film: URL, to target: URL) async throws {
    guard let ffmpeg = YouTube.find("ffmpeg") else { throw MediaError("没有找到 ffmpeg。") }
    let part = target.deletingLastPathComponent().appending(path: "part-preview.mp4")
    let process = Process()
    process.executableURL = ffmpeg
    // Two threads: more would not run any faster in the background, and at 8K each one takes memory.
    process.arguments = [
      "-nostdin", "-v", "error", "-y", "-threads", "2", "-i", film.path, "-map", "0:v:0", "-an",
      "-vf", "scale=1280:720:force_original_aspect_ratio=decrease:force_divisible_by=2,fps=30",
      "-c:v", "h264_videotoolbox", "-b:v", "2500k", "-g", "30", "-movflags", "+faststart", part.path,
    ]
    process.qualityOfService = .background
    process.standardInput = FileHandle.nullDevice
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
      if process.isRunning { process.terminate() }
    }
    guard status == 0 else {
      try? FileManager.default.removeItem(at: part)
      try Task.checkCancellation()
      throw MediaError("无法生成预览。")
    }
    try FileManager.default.moveItem(at: part, to: target)
  }
}
