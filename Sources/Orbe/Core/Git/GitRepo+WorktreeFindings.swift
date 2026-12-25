import Foundation

enum GitWorktreeCondition: Equatable {
  case missing
  case broken
  case intact

  init(ofWorktreeAt path: String) {
    guard FileManager.default.fileExists(atPath: path) else {
      self = .missing
      return
    }
    self = Self.isLinked(path) ? .intact : .broken
  }

  private static func isLinked(_ path: String) -> Bool {
    let read = { (gitDir: String, name: String) in
      GitWorktreeOperationProbe.readSmallRegularFile(
        atPath: (gitDir as NSString).appendingPathComponent(name)
      ).flatMap(GitWorktreeOperationProbe.trimmedFirstLine)
    }
    guard let gitDir = GitWorktreeOperationProbe.gitDir(worktreeAt: path),
      let pointer = read(gitDir, "gitdir")
    else { return false }
    let pointed = pointer.hasPrefix("/") ? pointer : "\(gitDir)/\(pointer)"
    return GitWorktreeRoot.normalizedPath(pointed)
      == GitWorktreeRoot.normalizedPath((path as NSString).appendingPathComponent(".git"))
      && read(gitDir, "locked") != "initializing"
  }
}

extension GitRepo {
  static func open(
    mainWorktree: String, runner: GitRunner = .shared, completion: @escaping (GitRepo?) -> Void
  ) {
    guard FileManager.default.fileExists(atPath: mainWorktree) else { return completion(nil) }
    runner.run(["rev-parse", "--absolute-git-dir"], cwd: mainWorktree) { output in
      let gitDir = output.stdoutText.trimmingCharacters(in: .newlines)
      let expected = [mainWorktree, (mainWorktree as NSString).appendingPathComponent(".git")]
        .map { GitWorktreeRoot.normalizedPath($0) }
      guard output.isSuccess, expected.contains(GitWorktreeRoot.normalizedPath(gitDir)) else {
        return completion(nil)
      }
      completion(GitRepo(root: mainWorktree, gitDir: gitDir, commonDir: gitDir, runner: runner))
    }
  }

  func commit(
    of revision: String, handle: GitRunner.Handle = .init(),
    completion: @escaping (String?) -> Void
  ) {
    runner.run(
      ["rev-parse", "--verify", "--quiet", "--end-of-options", "\(revision)^{commit}"], cwd: root,
      handle: handle
    ) { output in
      let oid = output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
      completion(output.isSuccess && !oid.isEmpty ? oid : nil)
    }
  }

  func commitCount(
    ofBranch branch: String, since commit: String, completion: @escaping (Int?) -> Void
  ) {
    countCommits(["refs/heads/\(branch)", "--not", commit], completion: completion)
  }

  func unreferencedCommitCount(at path: String, completion: @escaping (Int?) -> Void) {
    countCommits(
      ["HEAD", "--not", "--branches", "--tags", "--remotes"], options: ["-C", path],
      completion: completion)
  }

  func unpushedSubmoduleCommitCount(at path: String, completion: @escaping (Int?) -> Void) {
    guard let gitDir = GitWorktreeOperationProbe.gitDir(worktreeAt: path),
      let submodules = Self.submoduleGitDirs(in: gitDir)
    else { return completion(nil) }
    var total: Int? = 0
    let group = DispatchGroup()
    for submodule in submodules {
      group.enter()
      countCommits(
        ["HEAD", "--branches", "--glob=refs/stas[h]", "--not", "--remotes"],
        options: ["--git-dir=\(submodule)"]
      ) { count in
        total = total.flatMap { total in count.map { total + $0 } }
        group.leave()
      }
    }
    group.notify(queue: .main) { completion(total) }
  }

  private static func submoduleGitDirs(in gitDir: String) -> [String]? {
    let manager = FileManager.default
    let modules = (gitDir as NSString).appendingPathComponent("modules")
    guard manager.fileExists(atPath: modules) else { return [] }
    func search(_ folder: String) -> [String]? {
      guard let names = try? manager.contentsOfDirectory(atPath: folder) else { return nil }
      if names.contains("HEAD"), names.contains("objects") {
        return submoduleGitDirs(in: folder).map { [folder] + $0 }
      }
      var found: [String] = []
      for name in names {
        let child = (folder as NSString).appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: child, isDirectory: &isDirectory), isDirectory.boolValue
        else { continue }
        guard let nested = search(child) else { return nil }
        found += nested
      }
      return found
    }
    return search(modules)
  }

  private func countCommits(
    _ revisions: [String], options: [String] = [], completion: @escaping (Int?) -> Void
  ) {
    runner.run(options + ["rev-list", "--count"] + revisions, cwd: root) { output in
      completion(
        output.isSuccess
          ? Int(output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) : nil)
    }
  }
}
