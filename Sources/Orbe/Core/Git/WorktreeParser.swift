import Foundation

enum WorktreeParser {
  static let listOptions = ["--porcelain", "-z"]

  static func parse(_ text: String) -> [GitWorktree] {
    var out: [GitWorktree] = []
    var isFirst = true
    for block in text.components(separatedBy: "\0\0") {
      var path: String?
      var head = ""
      var branch: String?
      var isPrunable = false
      var lockReason: String?
      for line in block.split(separator: "\0") {
        if line.hasPrefix("worktree ") {
          path = String(line.dropFirst("worktree ".count))
        } else if line.hasPrefix("HEAD ") {
          head = String(line.dropFirst("HEAD ".count))
        } else if line.hasPrefix("branch ") {
          let ref = String(line.dropFirst("branch ".count))
          branch =
            ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        } else if line == "prunable" || line.hasPrefix("prunable ") {
          isPrunable = true
        } else if line == "locked" || line.hasPrefix("locked ") {
          lockReason = String(line.dropFirst("locked".count)).trimmingCharacters(in: .whitespaces)
        }
      }
      guard let path else { continue }
      out.append(
        GitWorktree(
          path: path, branch: branch, head: head, isMain: isFirst,
          isPrunable: isPrunable, lockReason: lockReason))
      isFirst = false
    }
    return out
  }
}
