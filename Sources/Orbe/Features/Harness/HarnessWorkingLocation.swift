import Foundation

struct HarnessWorkingLocation: Equatable, Sendable {
  let folderName: String
  let fullPath: String
  let branch: String?

  static func resolve(cwd: String, home: String = NSHomeDirectory()) -> HarnessWorkingLocation? {
    guard !cwd.isEmpty else { return nil }
    let root = GitWorktreeRoot.locate(cwd: cwd)
    return make(
      cwd: GitWorktreeRoot.normalizedPath(cwd),
      worktreeRoot: root,
      branch: root.flatMap(GitWorktreeRoot.branch(at:)),
      home: GitWorktreeRoot.normalizedPath(home))
  }

  static func make(
    cwd: String, worktreeRoot: String?, branch: String?, home: String
  ) -> HarnessWorkingLocation {
    let folderName: String
    if let worktreeRoot, cwd.hasPrefix(worktreeRoot + "/") {
      let relative = cwd.dropFirst(worktreeRoot.count + 1)
      folderName = leafName(of: worktreeRoot, home: home) + "/" + relative
    } else {
      folderName = leafName(of: cwd, home: home)
    }
    return HarnessWorkingLocation(
      folderName: folderName, fullPath: abbreviated(cwd, home: home), branch: branch)
  }

  private static func leafName(of path: String, home: String) -> String {
    path == home ? "~" : (path as NSString).lastPathComponent
  }

  private static func abbreviated(_ path: String, home: String) -> String {
    if path == home { return "~" }
    guard path.hasPrefix(home + "/") else { return path }
    return "~" + path.dropFirst(home.count)
  }
}
