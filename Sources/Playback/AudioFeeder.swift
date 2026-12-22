import AVFoundation
import os

/// Keeps an audio renderer supplied. All work happens on one serial queue.
final class AudioFeeder: @unchecked Sendable {
  let renderer = AVSampleBufferAudioRenderer()
  private let source: MediaSource
  private let queue = DispatchQueue(label: "local.av1play.audio", qos: .userInitiated)
  private var reader: AudioBufferReader?
  private var supplied = 0.0
  private let report: @Sendable (Int) -> Void

  /// `ready` is called once per start, when the clock may run.
  init(source: MediaSource, ready: @escaping @Sendable (Int) -> Void) {
    self.source = source
    report = ready
    renderer.audioTimePitchAlgorithm = .timeDomain
  }

  func start(_ generation: Int, at time: Double) {
    queue.async { [self] in
      renderer.stopRequestingMediaData()
      renderer.flush()
      supplied = 0
      do {
        reader = try source.audioBuffers(from: time)
      } catch {
        // Better a silent film than none.
        Logger(subsystem: "local.av1play.player", category: "audio").error("\(error, privacy: .public)")
        reader = nil
      }
      var announced = false
      renderer.requestMediaDataWhenReady(on: queue) { [self] in
        while renderer.isReadyForMoreMediaData {
          let buffer = try? reader?.next()
          if let buffer {
            renderer.enqueue(buffer)
            supplied += buffer.duration.seconds
          } else {
            renderer.stopRequestingMediaData()
          }
          if !announced && (buffer == nil || supplied > 0.2) {
            announced = true
            report(generation)
          }
          if buffer == nil { return }
        }
      }
    }
  }
  func stop() {
    queue.async { [self] in
      renderer.stopRequestingMediaData()
      renderer.flush()
      reader = nil
    }
  }
}
