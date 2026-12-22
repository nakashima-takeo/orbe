import OrbeTestSupport
import XCTest

@testable import Orbe

/// clean の鮮度パイプライン（`WorktreePaletteDataProvider`）。実 git の一時リポジトリで、
/// **分類は prune の後にだけ撃つ**・**行ごとの準備完了は発行と着地の帳簿で決まる**・
/// **PR の状態は head 単位で畳む**の 3 点を固定する。
@MainActor
final class WorktreeCleanFreshnessTests: OrbeTestCase {
  var dir: URL!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-freshness-\(UUID().uuidString)")
    try TempGitRepo.place(at: dir)
  }

  // MARK: - prune の後にだけ分類する

  /// **prune が失敗しても分類は始まる。** 手元の ref が最良で、ここで撃たないと clean が
  /// 1 行も出ないまま固まる（remote を持たないリポジトリで `fetch --prune` は必ず落ちる）。
  func testClassificationLandsEvenWhenPruneFails() {
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil }, "prune の失敗で止まらない")
    XCTAssertFalse(provider.classificationPending, "材料が出揃えば待機は解ける")
  }

  /// 非 GitHub リポジトリでは PR 軸に確認対象が無い（`.loaded([])`）ので、**従来どおり git の事実
  /// だけで安全群が立ち、行は確定している**。prune が `[gone]` を確定させて初めてこの行が出る。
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

  /// **gh が prune より先に着地しても、そこでプローブは飛ばない。** gh の往復は 1 本 1 秒前後・
  /// prune は数秒なので、実機で日常的に起きる順序。ここが破れると最初の確定が prune 前データで
  /// 起き、prune 後に安全群へ移った行が二度と自動チェックされない（確定は 1 度きりなので）。
  func testGitHubLandingBeforePruneFiresNoProbe() throws {
    let releaseFetch = try makeSlowRemote()
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    // prune は門を開けるまで着地しないので、worktree 一覧の着地だけを待てば「prune 未着地」の窓に居る。
    XCTAssertTrue(waitUntil(20) { !provider.facts.worktrees.isEmpty })
    XCTAssertNil(model.classification, "前提: まだ prune が着地していない")

    // ここから先は同期。completion はメインで返るので、この間に prune が割り込むことはない。
    provider.facts.probedGitHubState = .ready
    provider.branchPRFetches = ["feat/x": .fetching]
    provider.applyFetchedBranchPRs(
      head: "feat/x",
      [
        GitHubBranchPR(
          number: 5, headRefName: "feat/x", state: "MERGED", baseRefName: "develop",
          headRepository: Self.repository)
      ])
    XCTAssertTrue(provider.probingPaths.isEmpty, "gh 着地は prune 前にプローブを撃たない")
    XCTAssertNil(model.classification)

    releaseFetch()
    XCTAssertTrue(waitUntil(30) { model.classification != nil }, "prune 着地後に初めて分類が出る")
    XCTAssertTrue(waitUntil(30) { !provider.classificationPending })
  }

  // MARK: - 発行と着地の帳簿

  /// **帳簿は多重集合。** 全量発行と差分発行が同じ path に重なったら、両方着地するまで
  /// その行は「揃っていない」（先に着地したほうで確定と読むと、本命より先に選べてしまう）。
  func testProbeLedgerIsAMultiset() throws {
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.classification != nil && !provider.classificationPending })
    let repo = try XCTUnwrap(provider.facts.repo)
    // 比較は git が返した path そのもの（一時ディレクトリは symlink 越しに見える）。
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

  // MARK: - head 単位の PR 状態

  /// `branchPRStates` の分岐と、**1 本の失敗が他の head を巻き込まない**こと。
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
    provider.branchPRFetches = ["feat/x": .fetching, "feat/y": .fetching]
    let pr = GitHubBranchPR(
      number: 9, headRefName: "feat/x", state: "OPEN", baseRefName: "main",
      headRepository: Self.repository)
    provider.applyFetchedBranchPRs(head: "feat/x", [pr])
    provider.applyFetchedBranchPRs(head: "feat/y", nil)

    XCTAssertEqual(provider.branchPRStates["feat/x"], .loaded([pr]))
    XCTAssertEqual(provider.branchPRStates["feat/y"], .failed, "落ちた head だけが失敗として残る")
    XCTAssertEqual(provider.landedBranchPRs, ["feat/x": [pr]], "着地した事実は失敗に巻き込まれない")

    GitHubCache.shared.setBranchPullRequests([], head: "feat/y", for: repo.commonDir)
    XCTAssertEqual(
      provider.branchPRStates["feat/y"], .loaded([]), "前回セッションの結果があればそれで確定させる")

    // 未発行／取得中の head も同じ先描きに載る（ここが `.fetching` へ退化すると、開き直すたびに
    // 全行がスケルトンへ戻る）。
    provider.branchPRFetches = [:]
    XCTAssertEqual(provider.branchPRStates["feat/y"], .loaded([]), "未発行でも前回結果で先に描く")
    XCTAssertEqual(provider.branchPRStates["feat/x"], .fetching, "前回結果が無い head は取得中のまま")
  }

  /// **同じブランチを持つ worktree が 2 本あっても、問う head は 1 つ。** `git worktree add --force`
  /// は二重チェックアウトを通すので、worktree の並びをそのまま head の並びにすると同名が 2 度出る
  /// ——それを辞書へ起こす `branchPRStates` は重複キーで落ち、そのリポジトリではパレットが開けなくなる。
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

  // MARK: - 削除の終わり

  /// **削除を終えて選択画面へ戻った時点で、消した worktree は掃除の行にも一覧にも無い。** 削除前の分類のまま
  /// 選択画面へ戻ると、消した行が選べる行（チェック済みのまま）として復活し、次の ⌘↵ の対象に入る。
  func testDeletedWorktreeIsGoneWhenTheRunReturnsToSelection() throws {
    try makeWorktree("wt-keep", branch: "feat/keep")
    try makeWorktree("wt-drop", branch: "feat/drop")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })
    let drop = try XCTUnwrap(row(model, branch: "feat/drop"))
    let settled = expectation(description: "settled")
    // 削除の配線は `WindowController.wireWorktreeClean` と同じ（進捗をモデルへ、終わりで `settleCleanRun`）。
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

  /// **画面を開いた後に使われ始めた worktree は、ディレクトリもブランチも消えない。** 残りの削除は続き、使われなく
  /// なれば同じ依頼の再試行で消える。壊れると、動いているタブの作業ディレクトリと、未保存の編集の保存先を失う。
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

    // 1 件目の作業ツリーの汚れを調べている間に使われ始める（調べた結果は、この main キューの処理より後に届く）。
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

    // 使われているうちに削除を始めれば、汚れを調べている間に使われなくなっても残す（その間に保存された変更は、
    // 調べた結果に出ないことがある）。
    let released = delete([tab, edit], with: provider) { usage = WorktreeUsage() }
    XCTAssertEqual(released[tab.path], tabInUse)
    XCTAssertEqual(released[edit.path], documentInUse)

    XCTAssertTrue(waitUntil(30) { !provider.classificationPending })
    let retried = delete([tab, edit], with: provider)
    XCTAssertEqual(retried[tab.path], .succeeded(branch: "feat/tab", pruned: false))
    XCTAssertEqual(retried[edit.path], .succeeded(branch: "feat/edit", pruned: false))
  }

  // MARK: - ヘルパ

  /// 依頼を削除し、1 件ごとの結果をパスで集める。`onStart` は、1 件の削除を始めた直後に、main キューの処理として呼ぶ。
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

  /// origin を GitHub の `o/r` とし、その正式名が分かっている（remote の台帳が確定した）状態にする。
  /// 実際の origin は持たせない（fetch や gh が本物の GitHub へ行かないように）。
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

  /// `origin` を持ち、push 済みブランチの remote 側が消えている（prune で `[gone]` が立つ）形。
  /// origin は github.com ではないので gh レーンは `.notGitHub` に落ちる。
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
    // remote 側だけ消す（手元の remote-tracking ref は prune が落とす）。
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

  /// `fetch --prune` が、返した関数を呼ぶまで着地しない origin を用意する（gh の着地が prune より先に来る実機の順序を
  /// 手元で再現するため）。`uploadpack` を、門で止まるラッパーへ差し替えるだけなので、特別な transport も
  /// ネットワークも要らない。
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
