import Foundation

enum CustomSoundStore {
  nonisolated(unsafe) static var directoryURLOverride: URL?

  static func directoryURL() -> URL? {
    let url =
      directoryURLOverride ?? StateDir.base()?.appendingPathComponent("sounds", isDirectory: true)
    guard let url else { return nil }
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  static func isValidFileName(_ file: String) -> Bool {
    SettingDomain.isNonEmptySingleLine(file) && !file.unicodeScalars.contains("/")
      && file != "." && file != ".."
  }

  static func url(for file: String) -> URL? {
    guard isValidFileName(file), let dir = directoryURL() else { return nil }
    return dir.appendingPathComponent(file)
  }

  static func newFileName() -> String { "\(UUID().uuidString.lowercased()).wav" }

  static func collectGarbage(referenced: Set<String>) {
    guard let dir = directoryURL(),
      let files = try? FileManager.default.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil)
    else { return }
    for file in files where !referenced.contains(file.lastPathComponent) {
      try? FileManager.default.removeItem(at: file)
    }
  }
}
