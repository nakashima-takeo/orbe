import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WorktreeCleanFreshnessTests: OrbeTestCase {
  var dir: URL!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-freshness-\(UUID().uuidString)")
    try TempGitRepo.place(at: dir)
  }

  func testNonGitHubRepositoryStillProducesReadySafeRows() throws {
    try makeGoneBranchWithRemote()
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil })
    XCTAssertTrue(waitUntil(30) { !provider.classificationPending })

    let gone = try XCTUnwrap(row(model, branch: "feat/gone"))
    XCTAssertEqual(gone.group, .safe, "gh 抜きでも安全群は機能する")
    XCTAssertTrue(gone.isReady, "確認対象の無い PR 軸は待たない")
    XCTAssertEqual(provider.branchPRStates["feat/gone"], .loaded([]), "確かめて 0 件として畳む")
  }

  func testGitHubLandingBeforePruneFiresNoProbe() throws {
    let releaseFetch = try makeSlowRemote()
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(20) { !provider.facts.worktrees.isEmpty })
    XCTAssertNil(model.classification, "前提: まだ prune が着地していない")

    provider.facts.probedGitHubState = .ready
    let head = GitHubBranchRef(repo: Self.repository, branch: "feat/x")
    provider.branchPRFetches = [head: .fetching]
    let pr = GitHubBranchPR(
      number: 5, headRefName: head.branch, state: "MERGED", baseRefName: "develop",
      headRepository: head.repo)
    provider.applyFetchedBranchPRs(head: head, .loaded([pr]))
    XCTAssertTrue(provider.probingPaths.isEmpty, "gh 着地は prune 前にプローブを撃たない")
    XCTAssertNil(model.classification)

    releaseFetch()
    XCTAssertTrue(waitUntil(30) { model.classification != nil }, "prune 着地後に初めて分類が出る")
    XCTAssertTrue(waitUntil(30) { !provider.classificationPending })
  }

  func testProbeLedgerIsAMultiset() throws {
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.classification != nil && !provider.classificationPending })
    let repo = try XCTUnwrap(provider.facts.repo)
    let path = try XCTUnwrap(row(model, branch: "feat/x")).id
    XCTAssertTrue(try XCTUnwrap(row(model, branch: "feat/x")).isReady, "前提: 一巡した行は確定している")

    provider.startCleanProbe(repo, .all)
    provider.startCleanProbe(repo, .all)
    XCTAssertEqual(provider.probingPaths[path], 2, "重なった発行は 2 本として数える")
    XCTAssertTrue(provider.classificationPending)

    XCTAssertTrue(waitUntil(30) { provider.probingPaths.isEmpty }, "着地でどちらも減る")
    XCTAssertTrue(
      try XCTUnwrap(row(model, branch: "feat/x")).isReady, "両方着地して初めて確定へ戻る")
    XCTAssertFalse(provider.classificationPending)
  }

  func testBranchPRStatesFoldPerHead() throws {
    try makeWorktree("wt-x", branch: "feat/x")
    try makeWorktree("wt-y", branch: "feat/y")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.classification != nil && !provider.classificationPending })
    let repo = try XCTUnwrap(provider.facts.repo)

    provider.facts.probedGitHubState = nil
    XCTAssertEqual(
      provider.branchPRStates, ["feat/x": .fetching, "feat/y": .fetching],
      "可否が未確定の間はどの head も取得中（確認前を「確かめた」と読まない）")

    provider.facts.probedGitHubState = .ghMissing
    XCTAssertEqual(
      provider.branchPRStates, ["feat/x": .loaded([]), "feat/y": .loaded([])],
      "gh が使えないと確定したら確認対象そのものが無い")

    provider.facts.probedGitHubState = .ready
    settleRemoteLedger(provider, repo)
    let x = GitHubBranchRef(repo: Self.repository, branch: "feat/x")
    let y = GitHubBranchRef(repo: Self.repository, branch: "feat/y")
    provider.branchPRFetches = [x: .fetching, y: .fetching]
    let pr = GitHubBranchPR(
      number: 9, headRefName: "feat/x", state: "OPEN", baseRefName: "main",
      headRepository: Self.repository)
    provider.applyFetchedBranchPRs(head: x, .loaded([pr]))
    provider.applyFetchedBranchPRs(head: y, .failed(allowCache: true))

    XCTAssertEqual(provider.branchPRStates["feat/x"], .loaded([pr]))
    XCTAssertEqual(provider.branchPRStates["feat/y"], .failed, "落ちた head だけが失敗として残る")
    XCTAssertEqual(provider.landedBranchPRs, ["feat/x": [pr]], "着地した事実は失敗に巻き込まれない")

    GitHubCache.shared.setBranchPullRequests([], head: y, for: repo.commonDir)
    XCTAssertEqual(
      provider.branchPRStates["feat/y"], .loaded([]), "前回セッションの結果があればそれで確定させる")

    provider.branchPRFetches = [:]
    XCTAssertEqual(provider.branchPRStates["feat/y"], .loaded([]), "未発行でも前回結果で先に描く")
    XCTAssertEqual(provider.branchPRStates["feat/x"], .fetching, "前回結果が無い head は取得中のまま")
  }

  func testDuplicateBranchWorktreesFoldIntoOneHead() throws {
    try makeWorktree("wt-x", branch: "feat/x")
    XCTAssertTrue(
      git(["worktree", "add", "--force", "-q", dir.appendingPathComponent("wt-x2").path, "feat/x"])
        .isSuccess, "前提: --force は二重チェックアウトを通す")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)

    provider.load()
    XCTAssertTrue(waitUntil(20) { model.classification != nil && !provider.classificationPending })

    XCTAssertEqual(
      provider.facts.worktrees.filter { $0.branch == "feat/x" }.count, 2,
      "前提: 同じ head の worktree が 2 本")
    XCTAssertEqual(
      WorktreePaletteDataProvider.worktreeBranches(of: provider.facts.worktrees), ["feat/x"],
      "問うブランチは 1 つに畳む")
    XCTAssertEqual(provider.branchPRStates.count, 1)
  }

  func testDeletedWorktreeIsGoneWhenTheRunReturnsToSelection() throws {
    try makeWorktree("wt-keep", branch: "feat/keep")
    try makeWorktree("wt-drop", branch: "feat/drop")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })
    let drop = try XCTUnwrap(row(model, branch: "feat/drop"))
    let settled = expectation(description: "settled")
    model.onCleanExecute = { requests, token in
      provider.deleteWorktrees(requests, token: token) { progress in
        switch progress {
        case .started(let path): model.clean.markRunning(path: path)
        case .finished(let path, let outcome):
          model.clean.markFinished(path: path, outcome: outcome)
        }
      } completion: {
        model.settleCleanRun()
        settled.fulfill()
      }
    }
    let opensDrop = WorktreePaletteAction.open(.directory(path: drop.id))
    XCTAssertTrue(model.items.contains { $0.action == opensDrop }, "前提: 一覧に wt-drop の行がある")
    model.selectCategory(.clean)
    for row in model.clean.checkedRows where row.id != drop.id { model.clean.toggle(at: row.id) }
    if !model.clean.isChecked(drop) { model.clean.toggle(at: drop.id) }
    XCTAssertEqual(model.clean.checkedRows.map(\.id), [drop.id], "前提: 消すのは wt-drop だけ")

    model.executeClean()
    wait(for: [settled], timeout: 30)

    XCTAssertEqual(model.clean.phase, .selecting, "失敗が無ければ選択画面へ戻る")
    XCTAssertFalse(model.clean.rows.contains { $0.id == drop.id }, "消した行は掃除の行に無い")
    model.selectCategory(.all)
    XCTAssertFalse(model.items.contains { $0.action == opensDrop }, "消した worktree は一覧の行にも無い")
  }

  func testWorktreesThatCameIntoUseAreKeptUntilReleased() throws {
    try makeWorktree("wt-tab", branch: "feat/tab")
    try makeWorktree("wt-edit", branch: "feat/edit")
    try makeWorktree("wt-free", branch: "feat/free")
    var usage = WorktreeUsage()
    let model = WorktreePaletteModel()
    let provider = makeProvider(model, usage: { usage })
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })
    let requests = try ["feat/tab", "feat/edit", "feat/free"].map { branch in
      let found = try XCTUnwrap(row(model, branch: branch))
      return CleanDeleteRequest(
        path: found.id, branch: branch, head: found.head, deleteBranch: true)
    }
    let (tab, edit, free) = (requests[0], requests[1], requests[2])
    let document = edit.path + "/a.txt"

    let first = delete([tab, edit, free], with: provider) {
      usage = WorktreeUsage(
        tabs: [WorktreeTabSnapshot(cwd: tab.path, title: "", agentState: nil, isActive: true)],
        unsavedDocuments: [document])
    }

    let tabInUse = CleanOutcome.failed(
      CleanFailure(step: .inUse(.tab(cwd: tab.path, agentState: nil)), log: ""))
    let documentInUse = CleanOutcome.failed(
      CleanFailure(step: .inUse(.unsavedDocument(path: document)), log: ""))
    XCTAssertEqual(first[tab.path], tabInUse)
    XCTAssertEqual(first[edit.path], documentInUse)
    XCTAssertEqual(first[free.path], .succeeded(branch: "feat/free", pruned: false))
    let branches = git(["branch"]).stdoutText
    for kept in [tab, edit] {
      XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
      XCTAssertTrue(branches.contains(try XCTUnwrap(kept.branch)))
    }

    let released = delete([tab, edit], with: provider) { usage = WorktreeUsage() }
    XCTAssertEqual(released[tab.path], tabInUse)
    XCTAssertEqual(released[edit.path], documentInUse)

    XCTAssertTrue(waitUntil(30) { !provider.classificationPending })
    let retried = delete([tab, edit], with: provider)
    XCTAssertEqual(retried[tab.path], .succeeded(branch: "feat/tab", pruned: false))
    XCTAssertEqual(retried[edit.path], .succeeded(branch: "feat/edit", pruned: false))
  }

  private func delete(
    _ requests: [CleanDeleteRequest], with provider: WorktreePaletteDataProvider,
    onStart: @escaping () -> Void = {}
  ) -> [String: CleanOutcome] {
    var outcomes: [String: CleanOutcome] = [:]
    let done = expectation(description: "delete")
    provider.deleteWorktrees(requests, token: CleanRunToken()) { progress in
      switch progress {
      case .started: DispatchQueue.main.async { onStart() }
      case .finished(let path, let outcome): outcomes[path] = outcome
      }
    } completion: {
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return outcomes
  }

  private static let repository = GitHubRepoName(nameWithOwner: "o/r")

  private func settleRemoteLedger(_ provider: WorktreePaletteDataProvider, _ repo: GitRepo) {
    provider.facts.remoteListing = .read(["origin": "https://github.com/o/r.git"])
    GitHubCache.shared.setRepositoryName(
      .found(Self.repository), for: Self.repository, key: repo.commonDir)
  }

  func makeProvider(
    _ model: WorktreePaletteModel, usage: @escaping () -> WorktreeUsage = { WorktreeUsage() }
  ) -> WorktreePaletteDataProvider {
    WorktreePaletteDataProvider(
      cwd: dir.path, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, usage: usage, openLists: .idle())
  }

  private func makeGoneBranchWithRemote() throws {
    let remote = TestScratch.caseDir
      .appendingPathComponent("orbe-freshness-remote-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["init", "-q", "--bare", "-b", "main", remote.path], cwd: dir.path
      ).isSuccess)
    XCTAssertTrue(git(["remote", "add", "origin", remote.path]).isSuccess)
    XCTAssertTrue(git(["push", "-q", "-u", "origin", "main"]).isSuccess)
    XCTAssertTrue(git(["branch", "feat/gone", "main"]).isSuccess)
    XCTAssertTrue(git(["push", "-q", "-u", "origin", "feat/gone"]).isSuccess)
    try makeWorktree("wt-gone", branch: "feat/gone")
    XCTAssertTrue(
      GitRunner.shared.runSync(["branch", "-q", "-D", "feat/gone"], cwd: remote.path).isSuccess)
  }

  func makeWorktree(_ name: String, branch: String) throws {
    let path = dir.appendingPathComponent(name).path
    let exists = GitRunner.shared.runSync(
      ["rev-parse", "--verify", "-q", "refs/heads/\(branch)"], cwd: dir.path
    ).isSuccess
    let args =
      exists
      ? ["worktree", "add", "-q", path, branch] : ["worktree", "add", "-q", path, "-b", branch]
    XCTAssertTrue(git(args).isSuccess)
  }

  func row(_ model: WorktreePaletteModel, branch: String) -> CleanRow? {
    model.classification?.first { $0.branch == branch }
  }

  func makeSlowRemote() throws -> () -> Void {
    let remote = TestScratch.caseDir
      .appendingPathComponent("orbe-freshness-slow-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["init", "-q", "--bare", "-b", "main", remote.path], cwd: dir.path
      ).isSuccess)
    XCTAssertTrue(git(["remote", "add", "origin", remote.path]).isSuccess)
    XCTAssertTrue(git(["push", "-q", "-u", "origin", "main"]).isSuccess)
    let gate = remote.path + "-gate"
    try FileManager.default.createDirectory(atPath: gate, withIntermediateDirectories: true)
    let wrapper = dir.appendingPathComponent("slow-upload-pack").path
    try "#!/bin/sh\nwhile [ -d \"\(gate)\" ]; do sleep 0.05; done\nexec git-upload-pack \"$@\"\n"
      .write(toFile: wrapper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)
    XCTAssertTrue(git(["config", "remote.origin.uploadpack", wrapper]).isSuccess)
    return { try? FileManager.default.removeItem(atPath: gate) }
  }

  @discardableResult
  private func git(_ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: dir.path)
  }
}
