import Foundation

enum GitVersionEntry: Equatable {
  case file(String)
  case intentToAdd(String)
  case submodule(String)
}

enum GitStatusRead: Equatable {
  case changed(GitStatus)
  case unchanged
  case failed
}

extension GitRepo {
  static let statusArguments = [
    "--no-optional-locks", "status", "--porcelain=v2", "-z", "--branch", "--ahead-behind",
    "--renames", "--untracked-files=all", "--ignore-submodules=none",
  ]

  func readPathSpelling(completion: @escaping (GitPathSpelling) -> Void) {
    let arguments = ["config", "--type=bool", "--default=false", "core.ignorecase"]
    runner.run(arguments, cwd: root) { output in
      let value = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(GitPathSpelling(ignoresCase: output.isSuccess && value == "true"))
    }
  }

  func status(
    comparedTo previous: GitStatus?, spelling: GitPathSpelling,
    completion: @escaping (GitStatusRead) -> Void
  ) {
    runner.run(
      Self.statusArguments, cwd: root,
      transform: { output -> GitStatusRead in
        guard output.isSuccess else { return .failed }
        let status = GitStatus.parse(output.stdout, spelling: spelling)
        return status == previous ? .unchanged : .changed(status)
      }, completion: completion)
  }

  static let emptyBlobOIDs: Set<String> = [
    "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391",
    "473a0f4c3be8a93681a267e3b1e9a7dcda1185436fe141f7749120a303721813",
  ]

  func indexEntries(
    relativePaths: [String], spelling: GitPathSpelling,
    completion: @escaping ([String: GitVersionEntry]?) -> Void
  ) {
    guard !relativePaths.isEmpty else {
      completion([:])
      return
    }
    let settle = { (entries: [String: GitVersionEntry]) in
      let folded = spelling.folded(entries.keys)
      var found: [String: GitVersionEntry] = [:]
      for path in relativePaths {
        found[path] = spelling.gitPath(of: path, in: entries, folded: folded).flatMap {
          entries[$0]
        }
      }
      completion(found)
    }
    let magic = spelling.ignoresCase ? ":(icase,literal)" : ":(literal)"
    runner.run(
      ["ls-files", "-s", "-z", "--"] + relativePaths.map { magic + $0 }, cwd: root
    ) { [runner, root] output in
      guard output.isSuccess else {
        completion(nil)
        return
      }
      var (entries, emptyBlobPaths) = Self.parseIndexEntries(output.stdout)
      guard !emptyBlobPaths.isEmpty else {
        settle(entries)
        return
      }
      runner.run(
        ["diff-files", "-z", "--name-only", "--diff-filter=A", "--"]
          + emptyBlobPaths.map { ":(literal)" + $0 },
        cwd: root
      ) { diff in
        guard diff.isSuccess else {
          completion(nil)
          return
        }
        for record in diff.stdout.split(separator: 0) {
          guard let path = String(bytes: record, encoding: .utf8),
            case .file(let oid)? = entries[path]
          else { continue }
          entries[path] = .intentToAdd(oid)
        }
        settle(entries)
      }
    }
  }

  private static func parseIndexEntries(
    _ stdout: Data
  ) -> (entries: [String: GitVersionEntry], emptyBlobPaths: [String]) {
    var entries: [String: GitVersionEntry] = [:]
    var emptyBlobPaths: [String] = []
    for record in stdout.split(separator: 0) {
      guard let line = String(bytes: record, encoding: .utf8),
        let tab = line.firstIndex(of: "\t")
      else { continue }
      let fields = line[..<tab].split(separator: " ")
      guard fields.count == 3, fields[2] == "0" else { continue }
      let oid = String(fields[1])
      let path = String(line[line.index(after: tab)...])
      if fields[0] == "160000" {
        entries[path] = .submodule(oid)
      } else {
        entries[path] = .file(oid)
        if emptyBlobOIDs.contains(oid) { emptyBlobPaths.append(path) }
      }
    }
    return (entries, emptyBlobPaths)
  }

  func headEntries(
    relativePaths: [String], completion: @escaping ([String: GitVersionEntry]?) -> Void
  ) {
    treeEntries(at: "HEAD", relativePaths: relativePaths) { [runner, root] entries in
      if let entries { return completion(entries) }
      runner.run(["rev-parse", "-q", "--verify", "HEAD"], cwd: root) { probe in
        completion(probe.exited && probe.status == 1 ? [:] : nil)
      }
    }
  }

  func treeEntries(
    at commit: String, relativePaths: [String],
    completion: @escaping ([String: GitVersionEntry]?) -> Void
  ) {
    guard !relativePaths.isEmpty else {
      completion([:])
      return
    }
    runner.run(
      ["ls-tree", "-z", "--full-tree", commit, "--"] + relativePaths.map { ":(literal)" + $0 },
      cwd: root
    ) { output in
      guard output.isSuccess else { return completion(nil) }
      var entries: [String: GitVersionEntry] = [:]
      for record in output.stdout.split(separator: 0) {
        guard let line = String(bytes: record, encoding: .utf8),
          let tab = line.firstIndex(of: "\t")
        else { continue }
        let fields = line[..<tab].split(separator: " ")
        guard fields.count == 3 else { continue }
        let path = String(line[line.index(after: tab)...])
        switch fields[1] {
        case "blob": entries[path] = .file(String(fields[2]))
        case "commit": entries[path] = .submodule(String(fields[2]))
        default: continue
        }
      }
      completion(entries)
    }
  }

  func submoduleHead(relativePath: String, completion: @escaping (String?) -> Void) {
    let path = (root as NSString).appendingPathComponent(relativePath)
    runner.run(["rev-parse", "--show-toplevel", "HEAD"], cwd: path) { output in
      let lines = output.stdoutText.split(separator: "\n")
      guard output.isSuccess, lines.count == 2,
        GitWorktreeRoot.normalizedPath(String(lines[0])) == GitWorktreeRoot.normalizedPath(path)
      else { return completion(nil) }
      completion(String(lines[1]))
    }
  }

  func blob(oid: String, relativePath: String, completion: @escaping (Data?) -> Void) {
    runner.run(
      ["cat-file", "--filters", "--path=" + relativePath, oid], cwd: root
    ) { output in
      completion(output.isSuccess ? output.stdout : nil)
    }
  }
}
