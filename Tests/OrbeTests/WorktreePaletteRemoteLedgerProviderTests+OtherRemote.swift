import OrbeTestSupport
import XCTest

@testable import Orbe

/// head が origin 以外の remote にある PR を、まだ fetch していなくても、その remote の今の先頭から worktree を用意すること。
/// origin が自分の fork で、本体を upstream に登録したクローンの形。
///
/// 壊れると何が起きるか: 新しいパレットで本体の PR を選んでも「開けない」になる。`start_task` が本体の PR のタスクを
/// 「ブランチを決められない」で拒否する。
extension WorktreePaletteRemoteLedgerProviderTests {
  /// github.com の `repository` を指す remote `name` を、ローカルの bare リポジトリで立てる。ssh は起動しない:
  /// `core.sshCommand` を、git が渡す upload-pack のコマンドを bare に向けて実行するスクリプトにする。`branch` を main
  /// から 1 コミット進めて置き、その先頭を返す。
  private func serveRemote(_ name: String, _ repository: String, branch: String) throws -> String {
    let bare = dir.appendingPathComponent("\(name).git").path
    XCTAssertTrue(run(["init", "-q", "--bare", "-b", "main", bare], in: dir.path).isSuccess)
    XCTAssertTrue(git(["push", "-q", bare, "main"]).isSuccess)
    let tip = run(
      [
        "-c", "user.name=t", "-c", "user.email=t@example.com", "commit-tree", "main^{tree}", "-p",
        "main", "-m", branch,
      ], in: bare
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(run(["update-ref", "refs/heads/\(branch)", tip], in: bare).isSuccess)
    let ssh = dir.appendingPathComponent("\(name)-ssh").path
    try write(
      """
      #!/bin/sh
      for last; do :; done
      exec sh -c "$(printf '%s' "$last" | sed "s#'/\(repository).git'#'\(bare)'#")"
      """, to: ssh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh)
    XCTAssertTrue(git(["remote", "add", name, "ssh://git@github.com/\(repository).git"]).isSuccess)
    XCTAssertTrue(git(["config", "core.sshCommand", ssh]).isSuccess)
    XCTAssertTrue(git(["config", "ssh.variant", "simple"]).isSuccess)
    return tip
  }

  func testAPullRequestOnAnotherRemoteNotYetFetchedIsPreparedFromItsCurrentHead() throws {
    addRemote("origin", "me/r")
    let tip = try serveRemote("upstream", "org/r", branch: "feat")
    try answer("me/r", found: "me/r")
    try answer("org/r", found: "org/r")
    let subject = WorktreeBranchSubject.pullRequest(
      number: 9, head: GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "org/r"), branch: "feat")
    )
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        provider.facts.remoteFetchLanded && provider.facts.plan(for: subject) != .pending
      },
      "前提: 用意の仕方が決まる")
    XCTAssertFalse(
      git(["rev-parse", "--verify", "-q", "refs/remotes/upstream/feat"]).isSuccess,
      "前提: upstream はまだ fetch していない")

    let plan = provider.facts.plan(for: subject)
    XCTAssertEqual(plan, .open(.remoteBranch(name: "upstream/feat", existingWorktree: nil)))
    var outcome: WorktreeRepoFacts.PrepareOutcome?
    provider.facts.prepareDirectory(for: try XCTUnwrap(plan.destination(base: .defaultBranch))) {
      outcome = $0
    }
    XCTAssertTrue(waitUntil(30) { outcome != nil })
    guard case .resolved(.ready(let path))? = outcome else {
      return XCTFail("用意できる: \(String(describing: outcome))")
    }
    XCTAssertEqual(
      run(["rev-parse", "HEAD"], in: path).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines), tip, "upstream の今の先頭から作る")
  }
}
