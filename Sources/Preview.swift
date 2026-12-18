import AVFoundation
import AppKit
import CoreImage
import CryptoKit

// Thumbnails come from an already-decoded frame or AVFoundation's image generator.
// Opening the chooser never requires access to the original video.
enum Preview {
  private static let directory = URL.cachesDirectory
    .appending(path: Bundle.main.bundleIdentifier ?? "local.av1play.player")
    .appending(path: "Previews")
  private static let queue = DispatchQueue(label: "local.av1.preview", qos: .utility)
  private static func destination(_ url: URL) -> URL {
    let digest = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8))
    return directory.appending(path: digest.map { String(format: "%02x", $0) }.joined() + ".jpg")
  }
  static func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: destination(url).path)
  }
  static func load(_ url: URL, completion: @escaping (NSImage) -> Void) {
    let file = destination(url)
    queue.async {
      guard let data = try? Data(contentsOf: file), let image = NSImage(data: data) else { return }
      DispatchQueue.main.async { completion(image) }
    }
  }
  static func removeExcept(_ urls: [URL]) {
    let keep = Set(urls.map { destination($0).lastPathComponent })
    queue.async {
      let fm = FileManager.default
      let entries =
        (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
      for file in entries
      where file.pathExtension == "jpg" && !keep.contains(file.lastPathComponent) {
        try? fm.removeItem(at: file)
      }
    }
  }
  static func cache(_ image: CIImage, for url: URL) {
    queue.async {
      guard image.extent.width > 0, image.extent.height > 0,
        let space = CGColorSpace(name: CGColorSpace.sRGB)
      else { return }
      let scale = min(1440 / image.extent.width, 810 / image.extent.height, 1)
      let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      let context = CIContext(options: [.cacheIntermediates: false])
      guard let data = context.jpegRepresentation(of: small, colorSpace: space) else { return }
      DispatchQueue.main.async {
        // A pending decode must never restore a cleared history entry.
        guard RecentVideos.files.contains(url.standardizedFileURL) else { return }
        queue.async {
          try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
          if (try? data.write(to: destination(url), options: .atomic)) != nil {
            DispatchQueue.main.async {
              NotificationCenter.default.post(name: .previewReady, object: url)
            }
          }
        }
      }
    }
  }

  static func generate(for asset: AVURLAsset, seconds: Double) {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.maximumSize = CGSize(width: 1440, height: 810)
    generator.appliesPreferredTrackTransform = true
    let time = CMTime(seconds: seconds, preferredTimescale: 600)
    Task {
      if let result = try? await generator.image(at: time) {
        cache(CIImage(cgImage: result.image), for: asset.url)
      }
    }
  }
}

extension Notification.Name {
  static let previewReady = Notification.Name("LocalPreviewReady")
}
