import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerStartSourcesTests {
  final class StartRun {
    var saved: [StartConversationReply] = []
    var reply: StartConversationReply?
  }

  func beginConversation(from source: String) throws -> StartRun {
    let started = try session.controlStartConversation(
      StartConversationRequest(
        workspaceId: ids.main, agent: "claude", prompt: "直して", requestId: UUID(), source: source))
    XCTAssertEqual(started.ifInterrupted, StartConversationReply(outcome: .unknown))
    let run = StartRun()
    Task { run.reply = await started.finish(.observing(save: { run.saved.append($0) })) }
    return run
  }

  func tab(_ id: Int?) throws -> WorkspaceTab {
    try XCTUnwrap(session.workspaces[0].tabs.first { $0.id == id })
  }

  func startConversation(from source: String) throws -> StartConversationReply {
    try finish(beginConversation(from: source))
  }

  func finish(_ run: StartRun) throws -> StartConversationReply {
    pumpMain(until: { !run.saved.isEmpty || run.reply != nil }, timeout: 20, "用意が終わらない")
    if let tabId = run.saved.first?.tabId {
      XCTAssertEqual(run.saved, [StartConversationReply(outcome: .unknown, tabId: tabId)])
      setReportedState(try tab(tabId), "working", command: "claude")
    }
    pumpMain(until: { run.reply != nil }, "結果が返らない")
    return try XCTUnwrap(run.reply)
  }

  func startedWorktree(
    from source: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> String {
    let selected = session.activeTab?.id
    let reply = try startConversation(from: source)
    XCTAssertEqual(reply.outcome, .started, reply.message ?? "", file: file, line: line)
    let launches = tabTerminals.made.last { $0.tabId == reply.tabId }?.launches
    XCTAssertEqual(
      launches?.map(\.command), ["/bin/sh -c -- 'claude \"$@\"' _ -- '直して'"], file: file, line: line
    )
    XCTAssertEqual(session.activeWorkspace, 0, file: file, line: line)
    XCTAssertEqual(session.activeTab?.id, selected, file: file, line: line)
    return GitWorktreeRoot.normalizedPath(
      try XCTUnwrap(launches?.first?.cwd, file: file, line: line))
  }

  func revision(_ name: String, in folder: String? = nil) -> String {
    repo.git(["rev-parse", "--verify", "--quiet", name], in: folder ?? repo.root).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var worktreeCount: Int {
    repo.git(["worktree", "list"]).stdoutText.split(separator: "\n").count
  }

  func testEachSourceStartsInItsOwnWorktreeAndAgainInTheSameOne() throws {
    repo.git(["branch", "topic"])
    gitHub.issues = [.issue(12)]
    gitHub.pullRequests = [.pullRequest(34, head: "pr-head")]
    let cases = [
      ("branch:topic", "topic"), ("remote:origin/feat", "feat"), ("issue:12", "issue/12"),
      ("pr:34", "pr-head"),
    ]
    for (source, branch) in cases {
      let before = worktreeCount
      let path = try startedWorktree(from: source)
      XCTAssertEqual(path, destination(branch), source)
      XCTAssertEqual(GitWorktreeRoot.branch(at: path), branch, source)
      XCTAssertEqual(worktreeCount, before + 1, source)
      XCTAssertEqual(try startedWorktree(from: source), path, source)
      XCTAssertEqual(worktreeCount, before + 1, source)
    }
    XCTAssertEqual(gitHub.asked, 1, "手元の一覧にある Issue と PR は、問い合わせずに始める")
    for branch in ["feat", "pr-head"] {
      XCTAssertEqual(
        repo.git(["rev-parse", "--symbolic-full-name", "\(branch)@{upstream}"]).stdoutText
          .trimmingCharacters(in: .newlines), "refs/remotes/origin/\(branch)")
    }
  }

  func testAnIssueStartsWhenGitHubIsTheLastToAnswer() throws {
    gitHub.issues = [.issue(12)]
    gitHub.isHeld = true
    let run = try beginConversation(from: "issue:12")
    pumpMain(
      until: {
        guard let facts = session.worktreeStarts.values.first?.sources.facts,
          case .settled = facts.remoteLedger
        else { return false }
        return facts.remoteFetchLanded
      }, timeout: 20, "前提: fetch と、push 先のリポジトリの照合は終わっている")
    gitHub.deliver()
    nextTurn()
    XCTAssertTrue(run.saved.isEmpty, "前提: Issue の一覧は、まだ届いていない")
    gitHub.deliver()
    XCTAssertEqual(try finish(run).outcome, .started)
  }

  func testANewBranchIsMadeFromTheDefaultBranchWhateverTheMacUsedLast() throws {
    gitHub.issues = [.issue(12)]
    try advanceOrigin("main")
    repo.git(["checkout", "-q", "-b", "elsewhere"])
    repo.git(["commit", "-q", "--allow-empty", "-m", "elsewhere"])
    repo.git(["fetch", "-q", "origin"])
    repo.git(["remote", "set-head", "origin", "main"])
    let workspace = session.workspaces[0]
    session.rememberWorktreeBase("elsewhere", in: workspace)
    let paths = try ["new", "new", "issue:12"].map { try startedWorktree(from: $0) }
    XCTAssertEqual(Set(paths).count, 3, "「新しいブランチ」は、選ぶたびに作る")
    for (path, prefix) in zip(paths, ["work/", "work/", "issue/12"]) {
      XCTAssertEqual(GitWorktreeRoot.branch(at: path)?.hasPrefix(prefix), true, prefix)
      XCTAssertEqual(revision("HEAD", in: path), revision("refs/remotes/origin/main"), prefix)
    }
    XCTAssertEqual(workspace.lastWorktreeBase, "elsewhere")
  }

  func testAnExistingWorktreeStartsWithoutWaitingForTheFetch() throws {
    try holdFetches()
    XCTAssertEqual(try startedWorktree(from: "branch:main"), repo.root)
  }

  func testABranchBehindOriginIsUpdatedFirstOrUsedAsItIsWhenItCannotBe() throws {
    repo.git(["fetch", "-q", "origin"])
    for branch in ["feat", "pr-head"] {
      repo.git(["branch", "-q", "--track", branch, "origin/\(branch)"])
      try advanceOrigin(branch)
    }
    let old = revision("pr-head")
    let updated = try startedWorktree(from: "branch:feat")
    XCTAssertNotEqual(revision("HEAD", in: updated), old)
    XCTAssertEqual(revision("HEAD", in: updated), revision("refs/remotes/origin/feat"))

    try runBeforeSsh("mkdir \"\(gate).used\" 2>/dev/null || exit 1")
    let kept = try startedWorktree(from: "branch:pr-head")
    XCTAssertNotEqual(revision("refs/remotes/origin/pr-head"), old, "前提: 遅れていることは分かっている")
    XCTAssertEqual(revision("HEAD", in: kept), old)
  }

  func testACancelledStartDoesNotUpdateItsBranchLater() throws {
    repo.git(["fetch", "-q", "origin"])
    repo.git(["branch", "-q", "--track", "feat", "origin/feat"])
    try advanceOrigin("feat")
    let old = revision("refs/heads/feat")
    try runBeforeSsh(waitingAtGate)
    let request = StartConversationRequest(
      workspaceId: ids.main, agent: "claude", prompt: "直して", requestId: UUID(),
      source: "branch:feat")
    let started = try session.controlStartConversation(request)
    var isChosen = false
    Task { _ = await started.finish(.observing(setTitle: { _ in isChosen = true })) }
    pumpMain(until: { isChosen && hasReachedGate }, timeout: 20, "fetch が始まらない")
    weak var facts = session.worktreeStarts[request.requestId]?.sources.facts
    XCTAssertNotNil(facts)
    XCTAssertEqual(
      try Support.awaitMain {
        await self.session.controlCancelStart(request.requestId).finish(.observing())
      }, CancelStartReply(outcome: .cancelled))

    FileManager.default.createFile(atPath: gate, contents: nil)
    pumpMain(until: { facts == nil }, timeout: 20, "fetch の後の処理が終わらない")
    XCTAssertNotEqual(revision("refs/remotes/origin/feat"), old, "前提: origin より遅れている")
    XCTAssertEqual(revision("refs/heads/feat"), old)
  }

  func testNothingAsksForCredentialsOnTheMac() throws {
    TestEnvironment.set(["SSH_ASKPASS": "/opt/gui-askpass", "GIT_ASKPASS": "/opt/gui-askpass"])
    repo.git(["remote", "add", "fork", "ssh://git@github.com/acme/app.git"])
    repo.git(["fetch", "-q", "--all"])
    repo.git(["branch", "-q", "--track", "feat", "origin/feat"])
    try advanceOrigin("feat")
    let record = TestScratch.caseDir.appendingPathComponent("askpass").path
    let recording = "echo \"$SSH_ASKPASS $GIT_ASKPASS $GCM_INTERACTIVE\" >> \"\(record)\""
    try runBeforeSsh(recording)
    try installHook(recording)

    _ = try sources()
    _ = try startedWorktree(from: "branch:feat")
    _ = try startedWorktree(from: "remote:fork/pr-head")

    let recorded = try String(contentsOfFile: record, encoding: .utf8).split(separator: "\n")
    XCTAssertEqual(Set(recorded), ["/usr/bin/false /usr/bin/false never"])
  }

  func testAnUnknownSourceStartsNothing() throws {
    let before = (worktreeCount, session.store.allTabs().count)
    for source in [
      "", "main", "branch:", "branch:missing", "remote:origin/missing", "issue:99", "issue:x",
      "pr:99",
    ] {
      XCTAssertEqual(
        try startConversation(from: source),
        StartConversationReply(
          outcome: .failed, message: "選んだ候補が見つかりません。一覧を読み込み直してください。"), source)
    }
    gitHub.repository = .failure(.ghMissing)
    XCTAssertEqual(
      try startConversation(from: "issue:12").message,
      "gh が見つかりません — Issue・PR を出すには gh を入れてください")
    XCTAssertEqual(worktreeCount, before.0)
    XCTAssertEqual(session.store.allTabs().count, before.1)
  }

  private func runBeforeSsh(_ body: String) throws {
    let ssh = repo.git(["config", "core.sshCommand"]).stdoutText
      .trimmingCharacters(in: .newlines)
    let wrapper = try script("wrapped-ssh", "\(body)\nexec \"\(ssh)\" \"$@\"")
    repo.git(["config", "core.sshCommand", wrapper])
  }

  private func advanceOrigin(_ branch: String) throws {
    let origin = TestScratch.caseDir.appendingPathComponent("origin-github.git").path
    let tree = repo.git(["rev-parse", "\(branch)^{tree}"], in: origin).stdoutText
      .trimmingCharacters(in: .newlines)
    let commit = repo.git(
      [
        "-c", "user.name=o", "-c", "user.email=o@example.com", "commit-tree", tree, "-p", branch,
        "-m", "next \(branch)",
      ], in: origin
    ).stdoutText.trimmingCharacters(in: .newlines)
    XCTAssertTrue(
      repo.git(["update-ref", "refs/heads/\(branch)", commit], in: origin).isSuccess)
  }
}
