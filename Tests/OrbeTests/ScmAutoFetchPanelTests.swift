import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ScmAutoFetchPanelTests: OrbeTestCase {
  private var panel: ScmPanel?
  private var repo: TempGitRepo?
  private var origin: String?
  private var hook: GitHangFixture?

  override func tearDown() {
    panel?.isShown = false
    panel?.isLive = false
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    super.tearDown()
  }

  func testAVisiblePaneWithoutTheSourceControlPanelSeesTheRemoteAdvance() throws {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n")
    let panel = ScmPanel(root: repo.root)
    self.panel = panel
    panel.isLive = true
    pumpMain(until: { panel.branch?.upstream?.divergence != nil }, "先行・遅れが出る")
    let autoFetch = ScmAutoFetch.shared(for: try XCTUnwrap(panel.liveFiles?.repo))
    XCTAssertTrue(autoFetch.rules.isWanted, "パネルを出していなくても欲しがる")

    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    pumpMain(
      until: { panel.branch?.upstream?.divergence?.behind == 1 }, timeout: 20, "裏の fetch で遅れが 1")
    XCTAssertNil(panel.graph, "パネルを出していない間はグラフを読まない")

    panel.isLive = false
    XCTAssertFalse(autoFetch.rules.isWanted, "面が見えなくなれば欲しがらない")
  }

  func testAStoppedBackgroundFetchResumesWhenTheRemoteRefsMovedWhileThePaneWasHidden() throws {
    let (panel, autoFetch) = try panelWithABlockedBackgroundFetch()
    let repo = try XCTUnwrap(self.repo)

    panel.isLive = false
    panel.isLive = true
    pumpMain(until: { autoFetch.rules.isWanted }, "面がまた見える")
    XCTAssertTrue(
      holds(for: 1) { self.sshAttempts() == 1 && autoFetch.rules.isBlocked }, "値が同じなら止まったまま撃たない")

    panel.isLive = false
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "pushed"]).isSuccess)
    XCTAssertTrue(repo.git(["update-ref", "refs/remotes/origin/main", "HEAD"]).isSuccess)
    panel.isLive = true
    pumpMain(
      until: {
        sshAttempts() == 2 && autoFetch.rules.isBlocked && autoFetch.rules.refsAtBlock != nil
      },
      timeout: 20,
      "再開した裏の fetch が撃つ（また認証で止まる）")

    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "pushed again"]).isSuccess)
    XCTAssertTrue(repo.git(["update-ref", "refs/remotes/origin/main", "HEAD"]).isSuccess)
    pumpMain(
      until: { sshAttempts() == 3 }, timeout: 20, "面が見えている間に ref が動いた知らせでも再開する")
  }

  func testASyncWhosePullTalkedUnblocksTheBackgroundFetchEvenIfItsPushFails() throws {
    let (panel, autoFetch) = try panelWithABlockedBackgroundFetch()
    let repo = try XCTUnwrap(self.repo)
    let origin = try XCTUnwrap(self.origin)
    for args in [
      ["remote", "set-url", "origin", origin],
      ["remote", "set-url", "--push", "origin", origin + "-nowhere"],
      ["config", "remote.origin.followRemoteHEAD", "never"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }

    panel.control.sync()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "同期が終わる")
    guard case .git(.reason)? = panel.control.failure?.cause else {
      return XCTFail("前提: push の段がリモートと話せずに落ちる（\(String(describing: panel.control.failure))）")
    }
    XCTAssertFalse(autoFetch.rules.isBlocked)
  }

  private func panelWithABlockedBackgroundFetch() throws -> (ScmPanel, ScmAutoFetch) {
    let repo = try TempGitRepo()
    let origin = repo.addOrigin()
    let script = TestScratch.caseDir.appendingPathComponent("denied-ssh.sh").path
    let log = sshAttemptsLog
    try """
    #!/bin/sh
    [ "$1" = -G ] || echo attempt >> '\(log)'
    echo 'git@example.invalid: Permission denied (publickey).' >&2
    exit 255

    """.write(toFile: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    XCTAssertTrue(repo.git(["config", "core.sshCommand", script]).isSuccess)
    XCTAssertTrue(
      repo.git(["remote", "set-url", "origin", "ssh://git@example.invalid/r.git"]).isSuccess)
    let panel = ScmPanel(root: repo.root)
    self.panel = panel
    panel.isLive = true
    pumpMain(until: { panel.liveFiles?.repo != nil }, "根の git dir が分かる")
    let autoFetch = ScmAutoFetch.shared(for: try XCTUnwrap(panel.liveFiles?.repo))
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    pumpMain(
      until: { autoFetch.rules.isBlocked && autoFetch.rules.refsAtBlock != nil }, timeout: 20,
      "裏の fetch が認証で止まり、その時点の remote 追跡 ref を読む")
    self.repo = repo
    self.origin = origin
    return (panel, autoFetch)
  }

  private var sshAttemptsLog: String {
    TestScratch.caseDir.appendingPathComponent("ssh-attempts").path
  }

  private func sshAttempts() -> Int {
    ((try? String(contentsOfFile: sshAttemptsLog, encoding: .utf8)) ?? "").split(separator: "\n")
      .count
  }

  private func panelWithAStubbornBackgroundFetch(
    advancing branch: String = "main"
  ) throws -> (ScmPanel, ScmAutoFetch) {
    let repo = try TempGitRepo()
    repo.addOrigin()
    try repo.advanceOrigin(writing: "o.txt", "o\n", onto: branch)
    let hook = try GitHangFixture()
    try hook.installScript(
      "reference-transaction",
      body: "[ -e \"\(hook.started)\" ] && exit 0\ntrap '' TERM\n\(hook.waitingBody)")
    self.hook = hook
    XCTAssertTrue(repo.git(["config", "core.hooksPath", hook.dir.path]).isSuccess)
    let panel = ScmPanel(root: repo.root)
    self.panel = panel
    panel.isLive = true
    panel.isShown = true
    pumpMain(until: { panel.liveFiles?.repo != nil }, "根の git dir が分かる")
    let autoFetch = ScmAutoFetch.shared(for: try XCTUnwrap(panel.liveFiles?.repo))
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    pumpMain(
      until: { autoFetch.rules.isRunning && FileManager.default.fileExists(atPath: hook.started) },
      "裏の fetch が ref を書き始める")
    self.repo = repo
    return (panel, autoFetch)
  }

  func testAHumanOperationThatWaitedRunsAfterTheBackgroundFetch() throws {
    let (panel, autoFetch) = try panelWithAStubbornBackgroundFetch()
    panel.control.fetch()
    let operation = try XCTUnwrap(panel.control.operations.first)
    pumpMain(until: { panel.control.cardOperation === operation }, "待つ間も実行中の札に出る")
    try XCTUnwrap(hook).release()

    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "待ちが明けて走り、終わる")
    XCTAssertNil(panel.control.failure)
    XCTAssertEqual(autoFetch.rules.humans, 0)
    pumpMain(until: { panel.branch?.upstream?.divergence?.behind == 1 }, "人の fetch が通った")
  }

  func testCommitAndPushCommitsWhatWasShownWhileTheBackgroundFetchRuns() throws {
    let (panel, autoFetch) = try panelWithAStubbornBackgroundFetch()
    let repo = try XCTUnwrap(self.repo)
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { panel.changes.staged.count == 1 }, "a.txt がステージ済み")
    XCTAssertTrue(autoFetch.rules.isRunning, "前提: 裏の fetch はまだ終わっていない")

    panel.control.message = "a only"
    panel.commitSnapshot().commitAndPush()
    let operation = try XCTUnwrap(panel.control.operations.first)
    panel.control.stage([GitStatus.Row(path: "b.txt", originalPath: nil)])
    pumpMain(until: { operation.step == .network(.push) }, "push の段の前で待ち始める")
    try XCTUnwrap(hook).release()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "コミットしてプッシュとステージ")
    XCTAssertEqual(repo.git(["show", "--name-only", "--format=", "HEAD"]).stdoutText, "a.txt\n")
    XCTAssertEqual(autoFetch.rules.humans, 0)
  }

  func testTheWaitBeforeThePushStepShowsTheRunningCardAndStopsAtOnce() throws {
    let (panel, autoFetch) = try panelWithAStubbornBackgroundFetch(advancing: "other")
    let repo = try XCTUnwrap(self.repo)
    try repo.write("a.txt", "edited\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { panel.changes.staged.count == 1 }, "a.txt がステージ済み")

    panel.control.message = "a"
    panel.commitSnapshot().commitAndPush()
    let operation = try XCTUnwrap(panel.control.operations.first)
    pumpMain(
      until: { panel.control.cardOperation === operation && operation.step == .network(.push) },
      "push の段の前で待つ間も実行中の札に出る")
    XCTAssertTrue(autoFetch.rules.isRunning, "前提: 裏の fetch はまだ終わっていない")
    XCTAssertFalse(panel.control.isCommitting, "コミットの段は終わっている")

    operation.stop()
    XCTAssertTrue(panel.control.operations.isEmpty, "裏の fetch の終わりを待たずに終わる")
    XCTAssertNil(panel.control.failure)
    XCTAssertEqual(autoFetch.rules.humans, 0)
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "a\n")
    try XCTUnwrap(hook).release()
    pumpMain(until: { !autoFetch.rules.isRunning }, "裏の fetch が終わる")
    XCTAssertFalse(operation.isRunning, "push は走らない")
  }
}
