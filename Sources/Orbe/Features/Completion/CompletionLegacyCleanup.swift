import AppKit

enum CompletionLegacyCleanup {
  private static let beginMarker = "# >>> orbe completion >>>"
  private static let endMarker = "# <<< orbe completion <<<"

  static var zshrcURL: URL {
    let dir = CompletionShim.userZdotdir() ?? FileManager.default.homeDirectoryForCurrentUser.path
    return URL(fileURLWithPath: dir).appendingPathComponent(".zshrc")
  }

  private static func markerRange(in lines: [String]) -> ClosedRange<Int>? {
    guard let begin = lines.firstIndex(of: beginMarker),
      let end = lines[begin...].firstIndex(of: endMarker)
    else { return nil }
    return begin...end
  }

  static func removeManagedBlock(at url: URL = zshrcURL) {
    let target = url.resolvingSymlinksInPath()
    guard let text = try? String(contentsOf: target, encoding: .utf8) else { return }
    var lines = text.components(separatedBy: "\n")
    guard let range = markerRange(in: lines) else { return }
    var start = range.lowerBound
    if start > 0, lines[start - 1].isEmpty { start -= 1 }
    lines.removeSubrange(start...range.upperBound)
    try? lines.joined(separator: "\n").write(to: target, atomically: true, encoding: .utf8)
  }
}

extension WindowController {
  func cleanupLegacyCompletionIfNeeded() {
    guard AppStatePersistence.load()?.completionInstalled == true else { return }
    DispatchQueue.global(qos: .utility).async {
      CompletionLegacyCleanup.removeManagedBlock()
      DispatchQueue.main.async {
        AppStatePersistence.update { $0.completionInstalled = nil }
      }
    }
  }
}
