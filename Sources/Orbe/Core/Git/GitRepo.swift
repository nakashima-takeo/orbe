import Foundation

final class GitRepo {
  let root: String
  let gitDir: String
  let commonDir: String
  let worktreeQueueKey: GitWorktreeQueue.Key
  let runner: GitRunner

  init(root: String, gitDir: String, commonDir: String, runner: GitRunner) {
    self.root = root
    self.gitDir = gitDir
    self.commonDir = commonDir
    self.worktreeQueueKey = GitWorktreeQueue.Key(commonDir: commonDir)
    self.runner = runner
  }

  enum Opening {
    case opened(GitRepo)
    case outside
    case failed(GitFailure)

    var repo: GitRepo? {
      if case .opened(let repo) = self { repo } else { nil }
    }
  }

  static func open(
    cwd: String, runner: GitRunner = .shared, completion: @escaping (Opening) -> Void
  ) {
    runner.run(
      ["rev-parse", "--show-toplevel", "--absolute-git-dir", "--git-common-dir"], cwd: cwd,
      transform: { opening(from: $0, cwd: cwd, runner: runner) }, completion: completion)
  }

  private static func opening(
    from output: GitRunner.Output, cwd: String, runner: GitRunner
  ) -> Opening {
    let lines = output.stdoutText.split(separator: "\n").map(String.init)
    if output.isSuccess, lines.count >= 3 {
      let common =
        lines[2].hasPrefix("/")
        ? lines[2]
        : (cwd as NSString).appendingPathComponent(lines[2])
      return .opened(
        GitRepo(
          root: lines[0], gitDir: lines[1], commonDir: (common as NSString).standardizingPath,
          runner: runner))
    }
    guard let root = GitWorktreeRoot.locate(cwd: cwd),
      !isOutside(root, cwd: cwd, output: output)
    else { return .outside }
    return .failed(openingFailure(output, root: root))
  }

  private static func openingFailure(_ output: GitRunner.Output, root: String) -> GitFailure {
    guard !output.isSuccess else { return .reason("git returned an unreadable answer") }
    var lines = output.stderrText.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !output.timedOut, !lines.isEmpty else { return failure(from: output) }
    if lines.contains(where: rejectsUnnamedRepository) {
      let gitDir =
        GitWorktreeOperationProbe.gitDir(worktreeAt: root)
        ?? (root as NSString).appendingPathComponent(".git")
      lines.append("found \(gitDir), but git did not recognize it as a repository")
    }
    return .reason(lines.joined(separator: "\n"))
  }

  private static func rejectsUnnamedRepository(_ line: String) -> Bool {
    line.hasPrefix("fatal: not a git repository (or any")
      // git 2.54・2.55 は、`.git` ファイルの指す場所を (null) と書く。
      || line == "fatal: not a git repository: (null)"
  }

  private static func isOutside(_ root: String, cwd: String, output: GitRunner.Output) -> Bool {
    guard isSameVolume(cwd, root) else { return true }
    guard output.ending == .completed else { return false }
    return linksToMissingFolder(root)
      || output.stderrText.split(whereSeparator: \.isNewline).contains {
        $0.hasPrefix("fatal: this operation must be run in a work tree")
      }
  }

  private static func isSameVolume(_ cwd: String, _ root: String) -> Bool {
    var here = stat()
    var found = stat()
    guard stat(cwd, &here) == 0, stat(root, &found) == 0 else { return true }
    return here.st_dev == found.st_dev
  }

  private static func linksToMissingFolder(_ root: String) -> Bool {
    guard let gitDir = GitWorktreeOperationProbe.gitDir(worktreeAt: root) else { return false }
    var target = stat()
    return stat(gitDir, &target) != 0 && (errno == ENOENT || errno == ENOTDIR)
  }
}
