import Foundation

enum HarnessDroppedPaths {
  static func text(for urls: [URL], cwd: String) -> String {
    let root = components(GitWorktreeRoot.root(of: cwd))
    let base = components(GitWorktreeRoot.normalizedPath(cwd))
    return urls.map { quoted(removingControls(path(of: $0, root: root, base: base))) }
      .joined(separator: " ")
  }

  private static func path(of url: URL, root: [String], base: [String]) -> String {
    let target = components(comparablePath(url.path))
    guard target.starts(with: root) else { return url.path }
    let shared = zip(target, base).prefix { $0 == $1 }.count
    let names = target.dropFirst(shared)
    guard !names.isEmpty else { return url.path }
    let ascents = Array(repeating: "..", count: base.count - shared)
    return (ascents + names).joined(separator: "/")
  }

  private static func comparablePath(_ path: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    return (GitWorktreeRoot.normalizedPath(parent) as NSString)
      .appendingPathComponent((path as NSString).lastPathComponent)
  }

  private static func components(_ path: String) -> [String] {
    (path as NSString).pathComponents
  }

  private static func removingControls(_ path: String) -> String {
    String(
      String.UnicodeScalarView(
        path.unicodeScalars.filter { $0.properties.generalCategory != .control }))
  }

  private static func quoted(_ path: String) -> String {
    let scalars = path.unicodeScalars
    guard scalars.contains(where: { $0.properties.isWhitespace || $0 == "\"" }) else { return path }
    var escaped = String.UnicodeScalarView()
    for scalar in scalars {
      if scalar == "\\" || scalar == "\"" { escaped.append("\\") }
      escaped.append(scalar)
    }
    return "\"\(String(escaped))\""
  }
}
