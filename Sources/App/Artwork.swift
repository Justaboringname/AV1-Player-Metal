import AVFoundation
import AppKit
import CoreImage
import ImageIO
import SwiftUI

/// Decoded posters, scaled to what a view needs.
@MainActor
enum Posters {
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = 160_000_000
    return cache
  }()

  static func image(_ file: URL, pixels: Int) async -> NSImage? {
    let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
    let key = "\(file.path)-\(pixels)-\(modified)" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let picture = await Task.detached(priority: .userInitiated) { () -> CGImage? in
      guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
          kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }.value
    guard let picture else { return nil }
    let image = NSImage(cgImage: picture, size: .zero)
    cache.setObject(image, forKey: key, cost: picture.width * picture.height * 4)
    return image
  }

  /// For films without artwork from the web: a frame of the film itself.
  static func make(from video: URL, to poster: URL) async {
    await Task.detached(priority: .utility) {
      guard let image = try? await frame(of: video) else { return }
      let context = CIContext(options: [.cacheIntermediates: false])
      let scale = min(1, 1920 / max(image.extent.width, 1))
      let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      try? context.writeJPEGRepresentation(
        of: small, to: poster, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }.value
  }
  private nonisolated static func frame(of video: URL) async throws -> CIImage? {
    let asset = AVURLAsset(url: video)
    let time = CMTime(seconds: try await asset.load(.duration).seconds * 0.2, preferredTimescale: 600)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    if let image = try? await generator.image(at: time).image { return CIImage(cgImage: image) }
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
    let source = try await AssetSource(asset: asset, videoTrack: track)
    let decoder = try VideoDecoder(frameDelay: 1, attachments: source.video.attachments)
    let packets = try source.videoPackets(from: time.seconds)
    while let packet = try packets.next() {
      _ = try decoder.send(packet)
      if case .frame(let pts) = try decoder.receive(drain: true) {
        try decoder.startFrame(pts)
        guard let frame = try decoder.finishFrame() else { return nil }
        let turn = source.video.transform
        // Core Image counts y upwards, so the rotation runs the other way.
        return CIImage(cvPixelBuffer: frame.image, options: [.toneMapHDRtoSDR: true])
          .transformed(by: CGAffineTransform(a: turn.a, b: -turn.b, c: -turn.c, d: turn.d, tx: 0, ty: 0))
      }
    }
    return nil
  }
}

/// A poster that fills its frame.
struct Poster: View {
  @Environment(LibraryStore.self) private var library
  let id: String
  let pixels: Int
  var symbol = true  // stand-in while there is no picture
  @State private var image: NSImage?

  var body: some View {
    Color(white: 0.09)
      .overlay {
        if let image {
          Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).transition(.opacity)
        } else if symbol {
          Image(systemName: "sparkles.tv").font(.system(size: 30, weight: .light)).foregroundStyle(.white.opacity(0.18))
        }
      }
      .clipped()
      .task(id: PosterKey(id: id, revision: library.film(id)?.channel)) { await load() }
  }
  private struct PosterKey: Equatable {
    let id: String
    let revision: String?
  }
  private func load() async {
    let file = library.poster(id)
    var found = await Posters.image(file, pixels: pixels)
    if found == nil {
      // YouTube posters are on their way. Without one, take a frame of the film.
      for _ in 0..<20 where library.film(id)?.page != nil || library.film(id) == nil {
        if FileManager.default.fileExists(atPath: file.path) { break }
        try? await Task.sleep(for: .seconds(0.5))
        if Task.isCancelled { return }
      }
      if let film = library.film(id), !FileManager.default.fileExists(atPath: file.path) {
        await Posters.make(from: library.video(film), to: file)
      }
      found = await Posters.image(file, pixels: pixels)
    }
    if Task.isCancelled { return }
    withAnimation(.easeOut(duration: 0.3)) { image = found }
  }
}

/// A scene, or a whole film, playing silently in a loop.
struct LoopingPreview: NSViewRepresentable {
  let file: URL
  let isScene: Bool
  let onReady: () -> Void

  func makeNSView(context: Context) -> PreviewView { PreviewView(file, isScene, onReady) }
  func updateNSView(_ view: PreviewView, context: Context) {}
  static func dismantleNSView(_ view: PreviewView, coordinator: ()) { view.end() }

  final class PreviewView: NSView {
    private let player: AVPlayer
    private var ready: NSKeyValueObservation?
    private var loop: NSObjectProtocol?

    init(_ file: URL, _ isScene: Bool, _ onReady: @escaping () -> Void) {
      player = AVPlayer(url: file)
      super.init(frame: .zero)
      let layer = AVPlayerLayer(player: player)
      layer.videoGravity = .resizeAspectFill
      layer.preferredDynamicRange = .standard  // Full HDR behind white text would outshine it.
      self.layer = layer
      wantsLayer = true
      player.isMuted = true
      player.preventsDisplaySleepDuringVideoPlayback = false
      ready = layer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
        if layer.isReadyForDisplay { DispatchQueue.main.async(execute: onReady) }
      }
      loop = NotificationCenter.default.addObserver(
        forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
      ) { [weak player] _ in
        player?.seek(to: .zero)
        player?.play()
      }
      Task { [player] in
        if !isScene {
          // Openings are often titles or black. Start inside the film.
          let length = (try? await player.currentItem?.asset.load(.duration).seconds) ?? 0
          await player.seek(to: CMTime(seconds: length * 0.2, preferredTimescale: 600))
        }
        player.play()
      }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func end() {
      player.pause()
      ready = nil
      if let loop { NotificationCenter.default.removeObserver(loop) }
      loop = nil
      player.replaceCurrentItem(with: nil)
    }
  }
}

/// Pictures for the slider, from the preview copy.
@MainActor @Observable
final class ScrubImages {
  private(set) var image: NSImage?
  private let generator: AVAssetImageGenerator?
  private var wanted: Double?
  private var busy = false

  init(preview: URL?) {
    generator = preview.map {
      let generator = AVAssetImageGenerator(asset: AVURLAsset(url: $0))
      generator.maximumSize = CGSize(width: 480, height: 270)
      generator.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
      generator.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
      return generator
    }
  }
  var isAvailable: Bool { generator != nil }

  func show(_ time: Double) {
    wanted = time
    guard !busy, let generator else { return }
    busy = true
    Task {
      while let time = wanted {
        wanted = nil
        if let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) {
          image = NSImage(cgImage: result.image, size: .zero)
        }
      }
      busy = false
    }
  }
}
