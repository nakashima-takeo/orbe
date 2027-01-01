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
      && read(gitDir, "locked") != GitWorktree.initializingLockReason
  }
}

struct GitWorktreeRegistrations {
  private var byPath: [String: [String]] = [:]

  init?(commonDir: String) {
    let worktrees = (GitWorktreeRoot.normalizedPath(commonDir) as NSString)
      .appendingPathComponent("worktrees")
    let manager = FileManager.default
    guard manager.fileExists(atPath: worktrees) else { return }
    guard let names = try? manager.contentsOfDirectory(atPath: worktrees) else { return nil }
    for name in names {
      let gitDir = "\(worktrees)/\(name)"
      guard manager.fileExists(atPath: gitDir + "/gitdir") else { continue }
      guard
        var worktree = GitWorktreeOperationProbe.readSmallRegularFile(atPath: gitDir + "/gitdir")
      else { return nil }
      while worktree.last?.isWhitespace == true { worktree.removeLast() }
      if worktree.hasSuffix("/.git") { worktree.removeLast("/.git".count) }
      if !worktree.hasPrefix("/") { worktree = "\(gitDir)/\(worktree)" }
      let path = GitWorktreeRoot.worktreePathKey(for: worktree)
      byPath[path, default: []].append(gitDir)
    }
  }

  func gitDirs(at path: String) -> [String] {
    byPath[GitWorktreeRoot.worktreePathKey(for: path)] ?? []
  }

  func uniqueGitDir(at path: String) -> String? {
    let matches = gitDirs(at: path)
    return matches.count == 1 ? matches.first : nil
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

  func unreferencedCommitCount(
    at path: String, holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping (Int?) -> Void
  ) {
    let revisions = ["--ignore-missing", "HEAD", "--not", "--branches", "--tags", "--remotes"]
    guard !Self.worktreeIsPresent(at: path) else {
      return countCommits(revisions, options: ["-C", path], completion: completion)
    }
    gitDirs(ofLostWorktreeAt: path, holding: lease) {
      self.countCommits(revisions, inEach: $0, completion: completion)
    }
  }

  func unpushedSubmoduleCommitCount(
    at path: String, holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping (Int?) -> Void
  ) {
    submoduleGitDirs(ofWorktreeAt: path, holding: lease) {
      self.countCommits(
        ["HEAD", "--branches", "--glob=refs/stas[h]", "--not", "--remotes"], inEach: $0,
        completion: completion)
    }
  }

  private func submoduleGitDirs(
    ofWorktreeAt path: String, holding lease: GitWorktreeQueue.Lease?,
    completion: @escaping ([String]?) -> Void
  ) {
    guard Self.worktreeIsPresent(at: path) else {
      return gitDirs(
        ofLostWorktreeAt: path, holding: lease, inside: Self.submoduleGitDirs(in:),
        completion: completion)
    }
    guard let gitDir = GitWorktreeOperationProbe.gitDir(worktreeAt: path) else {
      return completion(nil)
    }
    submoduleGitDirs(ofRepositoryAt: path, gitDir: gitDir, completion: completion)
  }

  private func gitDirs(
    ofLostWorktreeAt path: String, holding lease: GitWorktreeQueue.Lease?,
    inside: @escaping (String) -> [String]? = { [$0] },
    completion: @escaping ([String]?) -> Void
  ) {
    readRegistrations(
      holding: lease,
      transform: { registrations in
        var found: [String] = []
        for gitDir in registrations.gitDirs(at: path) {
          guard let gitDirs = inside(gitDir) else { return nil }
          found += gitDirs
        }
        return found
      }, completion: completion)
  }

  func linkedWorktreeOperations(
    at paths: [String], holding lease: GitWorktreeQueue.Lease? = nil,
    completion: @escaping ([String: GitWorktreeOperationState]) -> Void
  ) {
    guard !paths.isEmpty else { return completion([:]) }
    readRegistrations(
      holding: lease,
      transform: { registrations -> [String: GitWorktreeOperationState]? in
        var states: [String: GitWorktreeOperationState] = [:]
        for path in paths {
          guard let gitDir = registrations.uniqueGitDir(at: path) else { continue }
          if Self.worktreeIsPresent(at: path) {
            guard let current = GitWorktreeOperationProbe.gitDir(worktreeAt: path),
              GitWorktreeRoot.sameWorktreePath(current, gitDir)
            else { continue }
          }
          states[path] = GitWorktreeOperationProbe.detect(gitDir: gitDir)
        }
        return states
      },
      completion: { completion($0 ?? [:]) })
  }

  private func readRegistrations<Value>(
    holding lease: GitWorktreeQueue.Lease?,
    transform: @escaping (GitWorktreeRegistrations) -> Value?,
    completion: @escaping (Value?) -> Void
  ) {
    GitWorktreeQueue.read(worktreeQueueKey, holding: lease) { acquired, leave in
      guard acquired else {
        leave()
        return completion(nil)
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let found = GitWorktreeRegistrations(commonDir: self.commonDir).flatMap(transform)
        DispatchQueue.main.async {
          leave()
          completion(found)
        }
      }
    }
  }

  private func submoduleGitDirs(
    ofRepositoryAt folder: String, gitDir: String?, completion: @escaping ([String]?) -> Void
  ) {
    typealias Submodule = (folder: String, gitDir: String?)
    runner.run(
      ["-C", folder, "--git-dir=.git", "ls-files", "--stage", "-z"], cwd: root,
      transform: { output -> (gitDirs: [String], submodules: [Submodule])? in
        guard output.isSuccess, let modules = gitDir.map(Self.submoduleGitDirs(in:)) ?? []
        else { return nil }
        var submodules: [Submodule] = []
        for name in Self.submodulePaths(inIndex: output.stdout) {
          let submodule = "\(folder)/\(name)"
          let gitDir = submodule + "/.git"
          var isDirectory: ObjCBool = false
          guard FileManager.default.fileExists(atPath: gitDir, isDirectory: &isDirectory)
          else { continue }
          submodules.append((submodule, isDirectory.boolValue ? gitDir : nil))
        }
        return (modules + submodules.compactMap(\.gitDir), submodules)
      },
      completion: { found in
        guard let found else { return completion(nil) }
        var total: [String]? = found.gitDirs
        let group = DispatchGroup()
        for submodule in found.submodules {
          group.enter()
          self.submoduleGitDirs(ofRepositoryAt: submodule.folder, gitDir: submodule.gitDir) {
            let nested = $0
            total = total.flatMap { total in nested.map { total + $0 } }
            group.leave()
          }
        }
        group.notify(queue: .main) { completion(total) }
      })
  }

  private static func submodulePaths(inIndex entries: Data) -> Set<String> {
    Set(
      entries.split(separator: 0).filter { $0.starts(with: "160000 ".utf8) }
        .compactMap { $0.split(separator: UInt8(ascii: "\t"), maxSplits: 1).last }
        .map { GitRunner.lossyUTF8($0) })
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
    _ revisions: [String], inEach gitDirs: [String]?, completion: @escaping (Int?) -> Void
  ) {
    guard let gitDirs else { return completion(nil) }
    var total: Int? = 0
    let group = DispatchGroup()
    for gitDir in gitDirs {
      group.enter()
      countCommits(revisions, options: ["--git-dir=\(gitDir)", "--work-tree=\(gitDir)"]) { count in
        total = total.flatMap { total in count.map { total + $0 } }
        group.leave()
      }
    }
    group.notify(queue: .main) { completion(total) }
  }

  private func countCommits(
    _ revisions: [String], options: [String] = [], completion: @escaping (Int?) -> Void
  ) {
    runner.run(options + ["rev-list", "--count"] + revisions + ["--"], cwd: root) { output in
      completion(
        output.isSuccess
          ? Int(output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) : nil)
    }
  }
}
