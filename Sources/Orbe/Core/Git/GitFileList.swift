import Foundation

enum GitFileList {
  static let listedArguments = [
    "ls-files", "-z", "-t", "-s", "-c", "-d", "-o", "--exclude-standard",
  ]
  static let ignoredArguments = [
    "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory",
  ]

  static func nestedOptions(gitDir: String, workTree: String) -> [String] {
    ["-c", "core.fsmonitor=false", "--git-dir", gitDir, "--work-tree", workTree]
  }

  final class EmptyGitDirectory {
    let path: String

    init?() {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        "orbe-empty-git-\(UUID().uuidString)", isDirectory: true)
      do {
        for name in ["objects", "refs"] {
          try FileManager.default.createDirectory(
            at: url.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: url.appendingPathComponent("HEAD"))
      } catch {
        try? FileManager.default.removeItem(at: url)
        return nil
      }
      path = url.path
    }

    deinit {
      try? FileManager.default.removeItem(atPath: path)
    }
  }

  struct Listed: Equatable {
    var files: [String] = []
    var skipped: [String] = []
    var nestedRoots: [String] = []
  }

  private static let submoduleMode = "160000"

  static func parseListed(_ data: Data) -> Listed {
    var tracked: [String] = []
    var skipped: [String] = []
    var untracked: [String] = []
    var deleted = Set<String>()
    var nested: [String] = []
    for record in records(data) {
      guard record.count > 2, record.dropFirst().first == " " else { continue }
      let tag = record.first
      let rest = String(record.dropFirst(2))
      if tag == "?" {
        if rest.hasSuffix("/") {
          nested.append(String(rest.dropLast()))
        } else {
          untracked.append(rest)
        }
        continue
      }
      guard let tab = rest.firstIndex(of: "\t") else { continue }
      let fields = rest[..<tab].split(separator: " ")
      let path = String(rest[rest.index(after: tab)...])
      guard fields.count == 3, fields[0].count == 6, !path.isEmpty else { continue }
      if tag == "R" {
        deleted.insert(path)
      } else if fields[0] == submoduleMode {
        nested.append(path)
      } else if tag == "S" {
        skipped.append(path)
      } else {
        tracked.append(path)
      }
    }
    var seen = Set<String>()
    var listed = Listed()
    for path in tracked where !deleted.contains(path) && seen.insert(path).inserted {
      listed.files.append(path)
    }
    listed.files += untracked
    listed.skipped = skipped
    listed.nestedRoots = Array(Set(nested)).sorted()
    return listed
  }

  static func parseIgnored(_ data: Data) -> [String] {
    records(data).filter { !$0.hasSuffix("/") }
  }

  private static func records(_ data: Data) -> [String] {
    data.split(separator: 0).compactMap { String(bytes: $0, encoding: .utf8) }
  }
}
