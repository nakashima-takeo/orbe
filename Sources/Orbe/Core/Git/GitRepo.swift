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

  static func open(
    cwd: String, runner: GitRunner = .shared, completion: @escaping (GitRepo?) -> Void
  ) {
    runner.run(
      ["rev-parse", "--show-toplevel", "--absolute-git-dir", "--git-common-dir"], cwd: cwd
    ) { output in
      guard output.isSuccess else {
        completion(nil)
        return
      }
      let lines = output.stdoutText.split(separator: "\n").map(String.init)
      guard lines.count >= 3 else {
        completion(nil)
        return
      }
      let common =
        lines[2].hasPrefix("/")
        ? lines[2]
        : (cwd as NSString).appendingPathComponent(lines[2])
      completion(
        GitRepo(
          root: lines[0], gitDir: lines[1], commonDir: (common as NSString).standardizingPath,
          runner: runner))
    }
  }
}
