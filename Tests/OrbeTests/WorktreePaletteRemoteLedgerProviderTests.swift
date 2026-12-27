import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteRemoteLedgerProviderTests: OrbeTestCase {
  var dir: URL!
  var root: String!
  var ghDir: URL!

  let mine = GitHubRepoName(nameWithOwner: "me/r")

  override func setUpWithError() throws {
    let created = TestScratch.caseDir
      .appendingPathComponent("orbe-ledger-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
    dir = URL(fileURLWithPath: String(cString: realpath(created.path, nil)))
    root = dir.appendingPathComponent("repo").path
    try TempGitRepo.place(at: URL(fileURLWithPath: root))
    XCTAssertTrue(git(["config", "protocol.https.allow", "never"]).isSuccess)
    try stageGh()
  }

  func testCleanFactsWaitForTheCanonicalNameThenLinkRows() throws {
    addRemote("origin", "me/old-name")
    try answer("me/old-name", found: "me/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    try serveBranchPullRequests(
      "feat", "[\(branchPR(1, head: "feat", state: "OPEN", from: "me/r"))]")
    try gate("resolve")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        self.calls("R").contains("me/old-name") && model.classification != nil
          && provider.probingPaths.isEmpty
      }, "前提: 分類は着地し、正式名の問い合わせだけが着地していない")
    XCTAssertEqual(provider.branchPRStates["feat"], .fetching, "clean の PR の事実はまだ分からない")
    XCTAssertEqual(calls("H"), [], "同一性が決まるまでブランチの PR を問わない")

    try ungate("resolve")
    let open = GitHubBranchPR(
      number: 1, headRefName: "feat", state: "OPEN", baseRefName: "main", headRepository: mine)
    XCTAssertTrue(
      waitUntil(20) { provider.branchPRStates["feat"] == .loaded([open]) }, "答えの着地で自分の PR が事実になる")
  }

  func testLookupFiresOnceEachGitHubRemoteAfterBothLanesLand() throws {
    addRemote("origin", "me/r")
    addRemote("upstream", "base/r")
    XCTAssertTrue(git(["remote", "add", "mirror", "/srv/mirror.git"]).isSuccess)
    try answer("me/r", found: "me/r")
    try answer("base/r", found: "base/r")
    try gate("auth")
    try gate("resolve")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) { provider.facts.remoteListing != nil && model.classification != nil })
    XCTAssertTrue(holds(for: 1) { self.calls("R").isEmpty }, "認証確認が着地するまで撃たない")

    try ungate("auth")
    XCTAssertTrue(waitUntil(20) { self.calls("R").count == 2 }, "認証確認の着地で撃つ")
    var relanded = false
    provider.facts.loadGit(try XCTUnwrap(provider.facts.repo), classifying: false) {
      relanded = true
    }
    XCTAssertTrue(waitUntil(20) { relanded }, "前提: 問い合わせ中に git の一覧が引き直された")

    try ungate("resolve")
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteLedger != .pending })
    XCTAssertEqual(calls("R").sorted(), ["base/r", "me/r"])
  }

  func testUnverifiedLookupIsAskedAgainOnReopen() throws {
    addRemote("origin", "me/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    try serveBranchPullRequests(
      "feat", "[\(branchPR(1, head: "feat", state: "OPEN", from: "me/r"))]")
    let (_, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(waitUntil(20) { self.originUnverified(provider) })
    XCTAssertEqual(provider.branchPRStates["feat"], .failed, "安全群に入らない側に倒れる")
    var relanded = false
    provider.facts.loadGit(try XCTUnwrap(provider.facts.repo), classifying: false) {
      relanded = true
    }
    XCTAssertTrue(waitUntil(20) { relanded })
    XCTAssertEqual(calls("R"), ["me/r"], "同じ回では問い合わせ直さない")

    try answer("me/r", found: "me/r")
    try gate("auth")
    let (reopened, again) = makeProvider()
    again.load()
    XCTAssertTrue(waitUntil(20) { reopened.hasLoadedOnce })
    XCTAssertTrue(originUnverified(again), "問い直す前の台帳から、覚えた答えで読む")

    try ungate("auth")
    let open = GitHubBranchPR(
      number: 1, headRefName: "feat", state: "OPEN", baseRefName: "main", headRepository: mine)
    XCTAssertTrue(
      waitUntil(20) { again.branchPRStates["feat"] == .loaded([open]) }, "裏で問い直した正式名が着地すると直る")
    XCTAssertEqual(calls("R"), ["me/r", "me/r"], "確かめられない答えは開き直すと問い直す")
  }

  func testSecondOpenSettlesTheLedgerFromTheFirstFrameAndAsksAgainOnlyForUnverified() throws {
    addRemote("origin", "me/r")
    addRemote("upstream", "base/r")
    try answer("me/r", found: "me/r")
    try answerNotFound("base/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(
      waitUntil(20) { self.calls("R").count == 2 && provider.facts.remoteLedger != .pending })
    XCTAssertTrue(waitUntil(20) { !self.originUnverified(provider) }, "前提: 1 回目で origin の答えが揃う")

    try gate("auth")
    let (model, again) = makeProvider()
    again.load()
    XCTAssertTrue(waitUntil(20) { model.hasLoadedOnce })
    XCTAssertNotEqual(again.facts.remoteLedger, .pending, "認証確認より前の描画から台帳が確定している")
    XCTAssertFalse(originUnverified(again))

    try ungate("auth")
    XCTAssertTrue(waitUntil(20) { again.facts.githubReady })
    XCTAssertTrue(waitUntil(20) { self.calls("R").count == 3 })
    XCTAssertEqual(calls("R").sorted(), ["base/r", "base/r", "me/r"], "正式名の答えは問い合わせ直さない")
  }

  func testCleanPullRequestFactsFollowTheLocalBranchAndDropOtherForks() throws {
    addRemote("origin", "me/r")
    addRemote("upstream", "base/r")
    try answer("me/r", found: "me/r")
    try answer("base/r", found: "base/r")
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/main", "HEAD"]).isSuccess)
    let worktree = try addWorktree("wt-feat", branch: "feat")
    XCTAssertTrue(run(["branch", "-q", "--set-upstream-to=origin/main"], in: worktree).isSuccess)
    try serveBranchPullRequests(
      "feat",
      "[\(branchPR(6, head: "feat", state: "OPEN", from: "x/r")),"
        + "\(branchPR(5, head: "feat", state: "MERGED", from: "me/r", base: "develop"))]")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        guard case .loaded = provider.branchPRStates["feat"] else { return false }
        return model.classification != nil
      })

    XCTAssertEqual(calls("H"), ["me:feat"], "push 先のオーナーとローカルブランチ名で取得")
    XCTAssertEqual(
      provider.branchPRStates["feat"],
      .loaded([
        GitHubBranchPR(
          number: 5, headRefName: "feat", state: "MERGED", baseRefName: "develop",
          headRepository: mine)
      ]))
    let row = try XCTUnwrap(model.classification?.first { $0.branch == "feat" })
    XCTAssertTrue(row.vocabulary.contains(.mergedPR(5, base: "develop")), "自分の merged PR は事実になる")
    XCTAssertFalse(row.vocabulary.contains(.openPR(6)), "他人の fork のレビュー中 PR は事実にしない")
    XCTAssertEqual(calls("U"), [], "open な Issue・PR の一覧を問い合わせない")
  }

  func testCleanDiscardsCachedPRsOnOpenQueryFailureOnlyForAMatchingOpenPR() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    let key = try openRepo().commonDir
    let cache = GitHubCache.shared
    let matching = GitHubBranchRef(repo: mine, branch: "feat")
    let unrelated = GitHubBranchRef(repo: mine, branch: "other")
    func merged(_ head: GitHubBranchRef) -> GitHubBranchPR {
      GitHubBranchPR(
        number: 1, headRefName: head.branch, state: "MERGED", baseRefName: "main",
        headRepository: mine)
    }
    for (head, source) in [(matching, mine.value), (unrelated, "me/other")] {
      _ = try addWorktree("wt-\(head.branch)", branch: head.branch)
      cache.setBranchPullRequests([merged(head)], head: head, for: key)
      let open = branchPR(100, head: head.branch, state: "OPEN", from: source)
      let history = (1...99).reversed().map {
        branchPR($0, head: head.branch, state: "MERGED", from: mine.value)
      }
      try serveBranchPullRequests(head.branch, "[\(open),\(history.joined(separator: ","))]")
      try serveUnreachablePullRequests(head.branch, state: .open)
    }
    try gate("branch")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        self.calls("P").count == 2 && model.classification != nil && !model.classificationPending
      })
    XCTAssertEqual(model.clean.checkedRows.compactMap(\.branch).sorted(), ["feat", "other"])

    try ungate("branch")
    XCTAssertTrue(waitUntil(20) { !provider.branchPRFetches.values.contains(.fetching) })
    XCTAssertEqual(
      calls("P").sorted(),
      ["me/r me:feat all", "me/r me:feat open", "me/r me:other all", "me/r me:other open"])
    XCTAssertEqual(cache.entry(for: key)?.branchPullRequests, [unrelated: [merged(unrelated)]])
    XCTAssertEqual(provider.branchPRStates["feat"], .failed)
    let row = try XCTUnwrap(model.clean.rows.first { $0.branch == matching.branch })
    XCTAssertEqual(row.group, .caution)
    XCTAssertTrue(row.chips.contains(.unverified))
    XCTAssertFalse(model.clean.isChecked(row))
    XCTAssertEqual(provider.branchPRStates["other"], .loaded([merged(unrelated)]))
    XCTAssertEqual(model.clean.requests().compactMap(\.branch), ["other"])

    cache.setBranchPullRequests([merged(matching)], head: matching, for: key)
    provider.rebuild()
    XCTAssertEqual(provider.branchPRStates["feat"], .failed)
    XCTAssertFalse(model.clean.isChecked(row))
  }

  func testCleanStopsWaitingWhenGitHubTurnsOutReadyLast() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["remote", "add", "mirror", "/srv/mirror.git"]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/mirror/side", "HEAD"]).isSuccess)
    let worktree = try addWorktree("wt-side", branch: "side")
    XCTAssertTrue(run(["branch", "-q", "--set-upstream-to=mirror/side"], in: worktree).isSuccess)
    let (_, first) = makeProvider()
    first.load()
    XCTAssertTrue(
      waitUntil(20) { first.facts.remoteLedger != .pending && !self.originUnverified(first) })

    try gate("auth")
    let (model, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        provider.facts.remoteFetchLanded && model.classification != nil
          && provider.probingPaths.isEmpty
      }, "前提: gh の確認の他はすべて着地した")
    XCTAssertTrue(model.classificationPending, "前提: gh の確認を待っている")

    try ungate("auth")
    XCTAssertTrue(waitUntil(20) { !model.classificationPending }, "gh の確認が着地したら待機をやめる")
    XCTAssertEqual(calls("H"), [], "前提: 問い合わせるブランチの PR は無い")
    XCTAssertEqual(provider.branchPRStates["side"], .loaded([]), "取得の失敗にしない")
  }

  func testNonGitHubRepositoryDoesNotWaitForTheLedger() throws {
    XCTAssertTrue(git(["remote", "add", "origin", "/srv/origin.git"]).isSuccess)
    addRemote("upstream", "base/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(waitUntil(20) { model.classification != nil && !provider.classificationPending })
    XCTAssertEqual(provider.facts.remoteLedger, .pending, "前提: GitHub の remote の正式名は問い合わせない")
    XCTAssertEqual(provider.branchPRStates["feat"], .loaded([]))
  }
}
