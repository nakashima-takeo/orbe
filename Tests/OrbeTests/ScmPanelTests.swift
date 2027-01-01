import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ScmPanelTests: OrbeTestCase {
  var repo: TempGitRepo!
  var panel: ScmPanel!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  override func tearDown() {
    panel?.isShown = false
    panel?.isLive = false
    panel = nil
    repo = nil
    super.tearDown()
  }

  func show(until ready: @escaping (ScmPanel) -> Bool, _ message: String) {
    panel = ScmPanel(root: repo.root)
    panel.isLive = true
    panel.isShown = true
    pumpMain(until: { ready(self.panel) }, message)
  }

  func idle(_ message: String) {
    pumpMain(until: { self.panel.control.operations.isEmpty }, timeout: 20, message)
  }

  func freshRepo(addingOrigin: Bool) throws {
    if panel != nil {
      panel.isShown = false
      panel.isLive = false
      repo = try TempGitRepo()
    }
    if addingOrigin { repo.addOrigin() }
  }

  func testAnUnmanagedRootIsKnownWithoutAnyFileChange() throws {
    let plain = TestScratch.caseDir.appendingPathComponent("plain", isDirectory: true)
    let broken = TestScratch.caseDir.appendingPathComponent("broken", isDirectory: true)
    for dir in [plain, broken] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try "gitdir: /nonexistent/orbe/.git\n".write(
      to: broken.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

    for dir in [plain, broken] {
      panel?.isShown = false
      panel?.isLive = false
      panel = ScmPanel(root: GitWorktreeRoot.normalizedPath(dir.path))
      panel.isLive = true
      panel.isShown = true
      if dir == broken { XCTAssertNil(panel.opening, "前提: git に訊く判定はまだ済んでいない") }
      pumpMain(
        until: { self.panel.opening?.isOutside == true }, "\(dir.lastPathComponent): 管理外")
    }
  }

  func testRefreshAfterAFailureFindsThatTheRootIsNoLongerARepository() throws {
    try FixtureGit(directory: repo.dir).makeUnreadable()
    show(until: { $0.isUnavailable }, "調べ終わらない")
    guard case .failed = panel.opening else { return XCTFail("失敗にならない") }
    XCTAssertEqual(panel.listState, .none)

    try FileManager.default.removeItem(at: repo.dir.appendingPathComponent(".git"))
    panel.refresh()
    XCTAssertNil(panel.opening)
    XCTAssertEqual(panel.listState, .coming)
    pumpMain(until: { self.panel.opening?.isOutside == true }, "再読込で管理外にならない")
  }

  func testStagingKeepsKnowingWhetherTheHeadIsPushed() throws {
    try repo.write("c.txt", "c\n")
    show(until: { $0.isHeadPushed == false && $0.changes.changes.count == 1 }, "未 push の HEAD と変更")

    var knewWhileStaging = true
    panel.control.stage([GitStatus.Row(path: "c.txt", originalPath: nil)])
    pumpMain(
      until: {
        knewWhileStaging = knewWhileStaging && self.panel.isHeadPushed != nil
        return self.panel.control.operations.isEmpty
      }, timeout: 20, "ステージが終わる")
    XCTAssertTrue(knewWhileStaging, "ステージの間")
    XCTAssertTrue(
      holds(for: BatchDebounce.maximumDelay + 0.5) { self.panel.isHeadPushed != nil },
      "index の変化の後の読み直し")
    pumpMain(until: { self.panel.changes.staged.map(\.path) == ["c.txt"] }, "c.txt がステージ済みへ")
  }

  func testOwnCommitDoesNotMakeThePushStateUnknownAgain() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    show(until: { $0.isHeadPushed == true && $0.changes.changes.count == 1 }, "push 済みの HEAD と変更")

    panel.control.message = "local"
    panel.commitSnapshot().commit()
    idle("コミット")
    let head = repo.head()
    pumpMain(until: { self.panel.isHeadPushed == false }, "新しい HEAD は未 push と読む")
    XCTAssertEqual(panel.branch?.commit, head)
    XCTAssertTrue(
      holds(for: BatchDebounce.maximumDelay + 0.5) { self.panel.isHeadPushed != nil },
      "コミットの ref の変化が監視から届いた後")
    XCTAssertTrue(panel.commitState.canUndo)

    XCTAssertTrue(repo.git(["push", "-q", "origin", "feat"]).isSuccess)
    pumpMain(until: { !self.panel.commitState.canUndo }, "端末で push した後は取り消せない")
    XCTAssertFalse(panel.commitState.canAmend)
  }

  func testRightAfterItsOwnPushTheHeadCannotBeRewritten() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "local"]).isSuccess)
    show(until: { $0.commitState.canUndo }, "未 push の HEAD は取り消せる")

    panel.control.publish()
    pumpMain(until: { self.panel.control.operations.isEmpty }, timeout: 20, "公開")
    XCTAssertNil(panel.control.failure)
    XCTAssertFalse(panel.commitState.canUndo, "push の終わりの時点で前の値を使わない")
    pumpMain(until: { self.panel.isHeadPushed == true }, "push 済みと読む")
  }

  func testAHeadPushedWhileThePanelWasHiddenCannotBeRewrittenRightAfterItReappears() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "local"]).isSuccess)
    show(until: { $0.commitState.canUndo }, "未 push の HEAD は取り消せる")

    panel.isShown = false
    panel.isLive = false
    XCTAssertTrue(repo.git(["push", "-q", "origin", "feat"]).isSuccess)
    panel.isLive = true
    panel.isShown = true
    XCTAssertFalse(panel.commitState.canUndo, "読み直すまでは分からないとして押せない")
    pumpMain(until: { self.panel.isHeadPushed == true }, "push 済みと読む")
    XCTAssertFalse(panel.commitState.canUndo)
  }

  func testStagingTheSelectedRowClearsTheSelectionWithoutOpening() throws {
    for name in ["x1.txt", "x2.txt"] { try repo.write(name, "x\n") }
    show(until: { $0.changes.changes.count == 2 }, "変更の行")
    var opened = 0
    panel.onOpenRow = { _, _ in opened += 1 }

    panel.select(.file(.changes, "x2.txt"))
    panel.control.stage([GitStatus.Row(path: "x2.txt", originalPath: nil)])
    pumpMain(until: { self.panel.changes.changes.count == 1 }, "x2 がステージ済みへ")
    XCTAssertNil(panel.selection)
    XCTAssertEqual(opened, 0)

    panel.select(.allChanges)
    panel.control.stage([GitStatus.Row(path: "x1.txt", originalPath: nil)])
    pumpMain(until: { self.panel.changes.changes.isEmpty }, "x1 がステージ済みへ")
    XCTAssertEqual(panel.selection, .allChanges, "「すべての変更」行は区分の中身が替わっても選択が外れない")
  }

  func testRowsCatchUpWithTheLatestStatusOnALargeWorktree() throws {
    let untracked = 5000
    for index in 0..<untracked { try repo.write("u/\(index).txt", "u\n") }
    show(
      until: { $0.changes.changes.count == untracked && $0.count == untracked },
      "初めて出したパネルに全件の行と件数")

    XCTAssertTrue(repo.git(["add", "u/0.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "terminal"]).isSuccess)
    settle(changes: untracked - 1, "端末でコミットした後")

    panel.control.stage([GitStatus.Row(path: "u/1.txt", originalPath: nil)])
    idle("ステージ")
    pumpMain(until: { self.panel.changes.staged.count == 1 }, "u/1.txt がステージ済みへ")
    panel.control.message = "panel"
    panel.control.commit(.staged("u/1.txt"))
    idle("コミット")
    settle(changes: untracked - 2, "パネルでコミットした後")
  }

  private func settle(changes: Int, _ message: String) {
    pumpMain(
      until: {
        self.panel.graph?.commits.first?.oid == self.repo.head()
          && self.panel.changes.staged.isEmpty && self.panel.changes.changes.count == changes
          && self.panel.count == changes
      }, timeout: 20, message)
  }

  func testBulkActionsLeaveConflictedFilesAlone() throws {
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "side"]).isSuccess)
    try repo.write("a.txt", "side\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "side"]).isSuccess)
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "main\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "main"]).isSuccess)
    XCTAssertFalse(repo.git(["merge", "-q", "side"]).isSuccess, "前提: a.txt が競合する")
    try repo.write("b.txt", "edited\n")
    show(until: { $0.changes.changes.count == 2 }, "競合と変更の行")
    let header = try XCTUnwrap(panel.layout.index[.section(.changes)])

    var discarding: [String] = []
    panel.onDiscard = { files in discarding += files.map(\.path) }
    panel.press(header, .discardAll, in: panel.layout)
    XCTAssertEqual(discarding, ["b.txt"])

    panel.press(header, .stageAll, in: panel.layout)
    idle("すべてステージ")
    pumpMain(until: { self.panel.changes.staged.map(\.path) == ["b.txt"] }, "b.txt だけがステージ済みへ")
    XCTAssertEqual(
      repo.git(["diff", "--name-only", "--diff-filter=U"]).stdoutText, "a.txt\n", "競合のまま")
  }

  func testGitHubRepositoryResolvesLongestMatchingSlashedRemote() throws {
    repo.addOrigin()
    let shared = repo.head()
    XCTAssertTrue(
      repo.git(["remote", "set-url", "origin", "https://github.com/me/r.git"]).isSuccess)
    XCTAssertTrue(
      repo.git(["config", "remote.team.url", "https://github.com/org/team.git"]).isSuccess)
    XCTAssertTrue(
      repo.git(["config", "remote.team/fork.url", "https://github.com/org/fork.git"]).isSuccess)

    try repo.write("fork.txt", "fork\n")
    XCTAssertTrue(repo.git(["add", "fork.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "fork only"]).isSuccess)
    let forkOnly = repo.head()
    XCTAssertTrue(repo.git(["update-ref", "refs/remotes/team/fork/main", forkOnly]).isSuccess)

    XCTAssertTrue(repo.git(["switch", "-q", "-c", "team-side", shared]).isSuccess)
    try repo.write("team.txt", "team\n")
    XCTAssertTrue(repo.git(["add", "team.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "team only"]).isSuccess)
    let teamOnly = repo.head()
    XCTAssertTrue(repo.git(["update-ref", "refs/remotes/team/side", teamOnly]).isSuccess)

    show(
      until: { $0.remotes.count == 3 && !$0.remotesJob.isRunning && $0.liveFiles?.repo != nil },
      "3 つの remote を読み込む")

    func resolved(_ oid: String) -> GitHubRepoName? {
      var answer: GitHubRepoName?
      var done = false
      panel.gitHubRepository(of: oid) {
        answer = $0
        done = true
      }
      pumpMain(until: { done }, "GitHub リポジトリ解決")
      return answer
    }

    XCTAssertEqual(resolved(forkOnly), GitHubRepoName(nameWithOwner: "org/fork"))
    XCTAssertEqual(resolved(teamOnly), GitHubRepoName(nameWithOwner: "org/team"))
    XCTAssertEqual(resolved(shared), GitHubRepoName(nameWithOwner: "me/r"))
  }
}
