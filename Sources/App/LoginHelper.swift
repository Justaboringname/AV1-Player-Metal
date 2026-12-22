import Foundation

/// The owner's YouTube8K helper, when it is installed. It holds the Full Disk Access permission that
/// reading Safari's login needs, so this app does not have to ask for it, and it brings a yt-dlp that
/// is newer than Homebrew's. Without the helper, downloads use Homebrew's yt-dlp and no login.
enum LoginHelper {
  private static let app = URL(fileURLWithPath: "/Applications/YouTube8K.app")
  private static let folder = URL.applicationSupportDirectory.appending(path: "YouTube8K")

  static var python: URL? {
    let file = folder.appending(path: "env/bin/python3")
    return FileManager.default.isExecutableFile(atPath: file.path) ? file : nil
  }

  private static func file(_ id: String) -> URL { folder.appending(path: "cookies-\(id).txt") }

  /// Asks the helper to save the login for one download. Pass the result to discard() afterwards.
  static func cookies(for id: String) async -> URL? {
    guard python != nil, FileManager.default.fileExists(atPath: app.path) else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    // Through LaunchServices, so that macOS applies the helper's own permission.
    process.arguments = ["-g", "-n", "-W", "-a", app.path, "--args", YouTube.page(id).absoluteString, "cookies-only"]
    await withCheckedContinuation { done in
      process.terminationHandler = { _ in done.resume() }
      do { try process.run() } catch {
        process.terminationHandler = nil
        done.resume()
      }
    }
    return FileManager.default.fileExists(atPath: file(id).path) ? file(id) : nil
  }
  static func discard(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
}
