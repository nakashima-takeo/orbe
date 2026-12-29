import Foundation

enum Trash {
  nonisolated(unsafe) static var directoryOverride: URL?

  static func move(_ url: URL) throws {
    try move(url, into: directoryOverride)
  }

  static func move(_ url: URL, completion: @escaping (Bool) -> Void) {
    let directory = directoryOverride
    DispatchQueue.global(qos: .userInitiated).async {
      let moved = (try? move(url, into: directory)) != nil
      DispatchQueue.main.async { completion(moved) }
    }
  }

  private static func move(_ url: URL, into directory: URL?) throws {
    guard let directory else {
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
      return
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FileManager.default.moveItem(
      at: url, to: directory.appendingPathComponent(url.lastPathComponent))
  }
}
