import Foundation

struct FileReference: Equatable {
  let url: URL
  var lines: ClosedRange<Int>?

  func text(path: String) -> String {
    guard let lines else { return path }
    return lines.count == 1
      ? "\(path):\(lines.lowerBound)" : "\(path):\(lines.lowerBound)-\(lines.upperBound)"
  }

  func terminalInput(from cwd: String) -> String {
    let path = SurfaceView.escapeShellPath(
      GitWorktreeRoot.relativePath(of: url.path, from: cwd) ?? url.path)
    return text(path: Self.guardingHead(of: path)) + " "
  }

  private static func guardingHead(of path: String) -> String {
    guard let head = path.unicodeScalars.first, ["-", "+", "~", "="].contains(head) else {
      return path
    }
    return "./" + path
  }
}
