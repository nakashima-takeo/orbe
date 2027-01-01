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
    if saysOutside(output) || GitWorktreeRoot.locate(cwd: cwd) == nil { return .outside }
    return .failed(
      output.isSuccess ? .reason("git returned an unreadable answer") : failure(from: output))
  }

  private static func saysOutside(_ output: GitRunner.Output) -> Bool {
    let answers = [
      "fatal: not a git repository", "fatal: this operation must be run in a work tree",
    ]
    return output.ending == .completed
      && output.stderrText.split(whereSeparator: \.isNewline).contains { line in
        answers.contains(where: line.hasPrefix)
      }
  }
}
