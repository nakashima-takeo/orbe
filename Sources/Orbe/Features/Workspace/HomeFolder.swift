import Foundation
import OrbePaths
import os

enum HomeFolder {
  nonisolated(unsafe) static var urlOverride: URL?

  static var url: URL {
    urlOverride
      ?? url(
        isolatedStateDir: StateDir.isolatedBase,
        home: FileManager.default.homeDirectoryForCurrentUser, channel: OrbePaths.channel)
  }

  static func url(isolatedStateDir: URL?, home: URL, channel: OrbePaths.Channel) -> URL {
    if let isolatedStateDir {
      return isolatedStateDir.appendingPathComponent("home", isDirectory: true)
    }
    let name =
      switch channel {
      case .release: "orbe"
      case .dev: "orbe-dev"
      }
    return home.appendingPathComponent(name, isDirectory: true)
  }

  static func ensureDirectory() {
    do {
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
      Log.home.error(
        """
        folder not created: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }
}
