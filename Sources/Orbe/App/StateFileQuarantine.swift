import Foundation
import os

struct StateFileQuarantine {
  private var unsalvagedOriginal: URL?

  mutating func reset() {
    unsalvagedOriginal = nil
  }

  func permitsWrite(to url: URL) -> Bool {
    url != unsalvagedOriginal
  }

  mutating func quarantine(_ url: URL) {
    let fm = FileManager.default
    let dir = url.deletingLastPathComponent()
    let prefix = url.deletingPathExtension().lastPathComponent + "-broken-"
    let suffix = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
    let staleName =
      "^" + NSRegularExpression.escapedPattern(for: prefix) + #"\d{8}-\d{6}"#
      + NSRegularExpression.escapedPattern(for: suffix) + "$"
    let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
    for name in names where name.range(of: staleName, options: .regularExpression) != nil {
      try? fm.removeItem(at: dir.appendingPathComponent(name))
    }

    let stamp = DateFormatter()
    stamp.locale = Locale(identifier: "en_US_POSIX")
    stamp.dateFormat = "yyyyMMdd-HHmmss"
    let dest = dir.appendingPathComponent(prefix + stamp.string(from: Date()) + suffix)
    do {
      try fm.moveItem(at: url, to: dest)
      Log.state.notice(
        """
        quarantined unreadable \(url.lastPathComponent, privacy: .public) \
        to \(dest.lastPathComponent, privacy: .public) (\(dest.path, privacy: .private))
        """)
    } catch {
      guard fm.fileExists(atPath: url.path) else { return }
      unsalvagedOriginal = url
      Log.state.error(
        """
        quarantine failed for \(url.lastPathComponent, privacy: .public), save disabled: \
        \(Log.errorSummary(error), privacy: .public) (\(String(describing: error), privacy: .private)) \
        \(url.path, privacy: .private)
        """)
    }
  }
}
