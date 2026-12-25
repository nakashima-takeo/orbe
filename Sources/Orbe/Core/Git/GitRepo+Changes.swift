import Foundation

struct GitDiscardContent: Equatable {
  let rows: [GitStatus.Row]
  let trashed: Set<String>
}

extension GitRepo {
  func stage(
    rows: [GitStatus.Row], handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    select(rows, handle: handle) { selected in
      switch selected {
      case .failure(let failure): completion(failure)
      case .success(let selection):
        self.runOnPaths(
          ["add", "-A"], paths: selection.paths, handle: handle, completion: completion)
      }
    }
  }

  func unstage(
    rows: [GitStatus.Row], handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    runOnPaths(
      ["reset", "-q"], paths: rows.flatMap(\.paths), handle: handle, completion: completion)
  }

  func discard(
    _ content: GitDiscardContent, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    select(content.rows, handle: handle) { selected in
      switch selected {
      case .failure(let failure): completion(failure)
      case .success(let selection):
        self.discard(selection, seen: content.trashed, handle: handle, completion: completion)
      }
    }
  }

  private func discard(
    _ selection: Selection, seen trashed: Set<String>, handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    intentToAdd(among: selection.indexed, handle: handle) { found in
      let intended: Set<String>
      switch found {
      case .failure(let failure): return completion(failure)
      case .success(let found): intended = found
      }
      let restore = selection.indexed.subtracting(intended)
      guard selection.paths.allSatisfy({ restore.contains($0) != trashed.contains($0) }) else {
        return completion(.contentMismatch)
      }
      let unindex = ["rm", "--cached", "-q"]
      self.runOnPaths(unindex, paths: Array(intended), handle: handle) { removed in
        if let removed { return completion(removed) }
        let untracked = {
          self.blockers(of: restore, submodules: selection.submodules)
            + selection.paths.filter { !restore.contains($0) }
        }
        self.moveToTrash(untracked, handle: handle) { cleared in
          if let cleared { return completion(cleared) }
          let checkout = ["restore", "--worktree", "--no-recurse-submodules"]
          self.runOnPaths(checkout, paths: Array(restore), handle: handle, completion: completion)
        }
      }
    }
  }

  struct Selection {
    let paths: [String]
    let indexed: Set<String>
    let submodules: Set<String>
    let unmerged: Bool
  }

  func select(
    _ rows: [GitStatus.Row], handle: GitRunner.Handle,
    completion: @escaping (Result<Selection, GitWriteFailure>) -> Void
  ) {
    let asked = Set(rows.flatMap(\.paths))
    runner.run(
      ["ls-files", "-s", "-z"], cwd: root, handle: handle,
      transform: { listed -> Result<Selection, GitWriteFailure> in
        if let failure = GitWriteFailure.of(listed) { return .failure(failure) }
        var indexed = Set<String>()
        var submodules = Set<String>()
        var unmerged = false
        for entry in listed.stdout.split(separator: 0) {
          guard let tab = entry.firstIndex(of: 0x09) else { continue }
          if tab > entry.startIndex, entry[entry.index(before: tab)] != 0x30 { unmerged = true }
          if let path = String(bytes: entry[entry.index(after: tab)...], encoding: .utf8),
            asked.contains(path)
          {
            indexed.insert(path)
            if entry.starts(with: Self.gitlinkMode) { submodules.insert(path) }
          }
        }
        var paths: [String] = []
        for row in rows {
          if indexed.contains(row.path) || Self.exists(self.url(of: row.path)) {
            paths.append(row.path)
          }
          if let original = row.originalPath, indexed.contains(original) { paths.append(original) }
        }
        return .success(
          Selection(paths: paths, indexed: indexed, submodules: submodules, unmerged: unmerged))
      }, completion: completion)
  }

  private func intentToAdd(
    among paths: Set<String>, handle: GitRunner.Handle,
    completion: @escaping (Result<Set<String>, GitWriteFailure>) -> Void
  ) {
    guard !paths.isEmpty else {
      return DispatchQueue.main.async { completion(.success([])) }
    }
    runner.run(
      ["diff-files", "-z", "--name-only", "--diff-filter=A"], cwd: root, handle: handle,
      transform: { listed -> Result<Set<String>, GitWriteFailure> in
        if let failure = GitWriteFailure.of(listed) { return .failure(failure) }
        return .success(
          Set(
            listed.stdout.split(separator: 0).compactMap { String(bytes: $0, encoding: .utf8) }
              .filter(paths.contains)))
      }, completion: completion)
  }

  private static let gitlinkMode = Data("160000 ".utf8)

  private func blockers(of paths: Set<String>, submodules: Set<String>) -> [String] {
    var found: [String] = []
    var clear = Set<String>()
    for path in paths.sorted() {
      var parent = ""
      var blocked = false
      for component in path.split(separator: "/").dropLast() {
        parent = parent.isEmpty ? String(component) : parent + "/" + component
        guard !clear.contains(parent) else { continue }
        let type = Self.fileType(at: url(of: parent))
        guard type == nil || type == .typeDirectory else {
          if !found.contains(parent) { found.append(parent) }
          blocked = true
          break
        }
        clear.insert(parent)
        if type == nil { break }
      }
      if !blocked, !submodules.contains(path), Self.fileType(at: url(of: path)) == .typeDirectory {
        found.append(path)
      }
    }
    return found
  }

  func moveToTrash(
    _ paths: @escaping () -> [String], handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      var failure: GitWriteFailure?
      for url in paths().map(self.url(of:)) where Self.exists(url) {
        guard !handle.isCancelled else {
          failure = .cancelled
          break
        }
        do {
          try Trash.move(url)
        } catch {
          failure = .reason(error.localizedDescription)
          break
        }
      }
      DispatchQueue.main.async { completion(failure) }
    }
  }

  func runOnPaths(
    _ args: [String], paths: [String], handle: GitRunner.Handle,
    completion: @escaping (GitWriteFailure?) -> Void
  ) {
    guard !paths.isEmpty else { return DispatchQueue.main.async { completion(nil) } }
    let list = paths.map { $0 + "\0" }.joined()
    runner.run(
      args + ["--pathspec-from-file=-", "--pathspec-file-nul"], cwd: root, stdin: Data(list.utf8),
      environment: ["GIT_LITERAL_PATHSPECS": "1"], handle: handle
    ) { completion(.of($0)) }
  }

  private func url(of relativePath: String) -> URL {
    URL(fileURLWithPath: root).appendingPathComponent(relativePath)
  }

  private static func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
  }

  private static func fileType(at url: URL) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
  }
}
