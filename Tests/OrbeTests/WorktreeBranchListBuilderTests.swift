import XCTest

@testable import Orbe

/// Branches の一覧の組み立て（`WorktreeBranchListBuilder`）。壊れると、一覧の並び（タブの居ない worktree →
/// 未 checkout のブランチ → タブの居る worktree）が崩れるか、項目の ↵ が別の行き先を開くか、項目に別のブランチの
/// 件数・PR・状態が載る。
final class WorktreeBranchListBuilderTests: OrbeTestCase {

  /// 本体は並びの外に置き、残りは段の順に、段の中はブランチの新しい順（detached は段の末尾）に並ぶ。実体の無い
  /// worktree は項目にならず、そのブランチは未 checkout の段にも出ない。同名のローカルがあるリモートは出さない。
  /// 入れ子の worktree に居るタブは、内側の worktree にだけ付く。
  func testItemsAreOrderedByTierWithMainApart() {
    let input = WorktreeBranchListBuilder.Input(
      worktrees: [
        worktree("/repo", "main", isMain: true),
        worktree("/wt/a", "feat/a"),
        worktree("/wt/a/busy", "feat/busy"),
        worktree("/wt/detached", nil),
        worktree("/wt/e", "feat/e"),
        worktree("/wt/gone", "feat/gone", isPrunable: true),
      ],
      localBranches: ["feat/e", "feat/busy", "feat/c", "feat/a", "main", "feat/gone"].map(branch),
      remoteBranches: ["origin/feat/c", "origin/feat/d"].map(branch),
      tabs: [tab("/wt/a/busy/src")])

    let list = WorktreeBranchListBuilder.build(input)

    XCTAssertEqual(list.main?.path, "/repo")
    XCTAssertEqual(
      list.items.map(\.tier),
      [.unoccupied, .unoccupied, .unoccupied, .notCheckedOut, .notCheckedOut, .occupied])
    XCTAssertEqual(
      list.items.map(\.destination),
      [
        .directory(path: "/wt/e"), .directory(path: "/wt/a"), .directory(path: "/wt/detached"),
        .localBranch(name: "feat/c"), .remoteBranch(name: "origin/feat/d", existingWorktree: nil),
        .directory(path: "/wt/a/busy"),
      ])
  }

  /// 項目は自分の worktree・ブランチの事実を載せる: 着地した汚れの件数、fetch の着地後の upstream との差、
  /// 種別（ローカル／リモート）つきの名前で重ねた PR、居るタブを 1 つに畳んだ状態、アクティブなタブが居るか。
  func testItemCarriesTheFactsOfItsOwnWorktreeAndBranch() throws {
    let counts = GitWorktreeStatusCounts(modified: 2, untracked: 1)
    var input = WorktreeBranchListBuilder.Input(
      worktrees: [worktree("/repo", "main", isMain: true), worktree("/wt/a", "feat/a")],
      localBranches: [
        GitBranch(name: "feat/a", relativeDate: "1d", upstream: behindOrigin("feat/a", by: 3))
      ],
      remoteBranches: ["origin/feat/d"].map(branch),
      statuses: ["/wt/a": counts],
      tabs: [
        tab("/wt/a", state: "working"), tab("/wt/a/src", state: "waiting", isActive: true),
        tab("/repo", state: "idle"),
      ])

    let beforeFetch = try XCTUnwrap(
      WorktreeBranchListBuilder.build(input).items.first { $0.path == "/wt/a" })
    XCTAssertNil(beforeFetch.sync, "fetch の着地前は upstream との差を出さない")

    input.remoteFetchLanded = true
    let list = WorktreeBranchListBuilder.build(input).overlaying([
      .local("feat/a"): WorktreeBranchPRSummary(number: 1, state: .open),
      .local("feat/d"): WorktreeBranchPRSummary(number: 2, state: .closed),
      .remote("origin/feat/d"): WorktreeBranchPRSummary(number: 3, state: .merged),
    ])
    let worktreeItem = try XCTUnwrap(list.items.first { $0.path == "/wt/a" })
    XCTAssertEqual(worktreeItem.status, counts)
    XCTAssertEqual(worktreeItem.sync?.behind, 3)
    XCTAssertEqual(worktreeItem.pullRequest?.number, 1)
    XCTAssertEqual(worktreeItem.agentStateKind, .waiting, "waiting は working より前に出る")
    XCTAssertTrue(worktreeItem.isCurrent)

    let remoteItem = try XCTUnwrap(list.items.first { $0.name == "origin/feat/d" })
    XCTAssertEqual(remoteItem.pullRequest?.number, 3, "リモートの項目はリモート名で引く")

    let main = try XCTUnwrap(list.main)
    XCTAssertNil(main.status, "取得の着地前は件数を出さない")
    XCTAssertNil(main.agentStateKind, "idle のタブだけなら状態は出ない")
    XCTAssertFalse(main.isCurrent)
  }

  /// 同期ピルは origin を追跡するブランチにだけ立つ。fork の remote を追跡するブランチと、upstream が消えた
  /// （`[gone]`）ブランチには、遅れていても立たない（↵ で最新化の確認画面にも入らない）。
  func testSyncIsOnlyForBranchesTrackingAnExistingOriginBranch() {
    let fork = GitUpstream(
      short: "fork/feat/f", ref: "refs/remotes/fork/feat/f", remote: "fork",
      remoteRef: "refs/heads/feat/f", track: .counts(ahead: 0, behind: 2))
    let gone = GitUpstream(
      short: "origin/feat/g", ref: "refs/remotes/origin/feat/g", remote: "origin",
      remoteRef: "refs/heads/feat/g", track: .gone)
    let input = WorktreeBranchListBuilder.Input(
      worktrees: [worktree("/repo", "main", isMain: true)],
      localBranches: [
        GitBranch(name: "feat/f", relativeDate: "1d", upstream: fork),
        GitBranch(name: "feat/g", relativeDate: "1d", upstream: gone),
      ],
      remoteFetchLanded: true)

    let items = WorktreeBranchListBuilder.build(input).items

    XCTAssertEqual(items.map(\.name), ["feat/f", "feat/g"], "前提: どちらも未 checkout の行に出る")
    XCTAssertEqual(items.map(\.sync), [nil, nil])
  }

  private func worktree(
    _ path: String, _ branch: String?, isMain: Bool = false, isPrunable: Bool = false
  )
    -> GitWorktree
  {
    GitWorktree(path: path, branch: branch, head: "0", isMain: isMain, isPrunable: isPrunable)
  }

  private func branch(_ name: String) -> GitBranch {
    GitBranch(name: name, relativeDate: "1d", upstream: nil)
  }

  private func behindOrigin(_ name: String, by behind: Int) -> GitUpstream {
    GitUpstream(
      short: "origin/\(name)", ref: "refs/remotes/origin/\(name)", remote: "origin",
      remoteRef: "refs/heads/\(name)", track: .counts(ahead: 0, behind: behind))
  }

  private func tab(_ cwd: String, state: String? = nil, isActive: Bool = false)
    -> WorktreeTabSnapshot
  {
    WorktreeTabSnapshot(cwd: cwd, title: "", agentState: state, isActive: isActive)
  }
}
