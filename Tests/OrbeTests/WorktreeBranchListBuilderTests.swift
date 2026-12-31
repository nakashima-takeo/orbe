import XCTest

@testable import Orbe

final class WorktreeBranchListBuilderTests: OrbeTestCase {

  func testItemsAreOrderedByTierWithMainApart() {
    let input = WorktreeBranchListBuilder.Input(
      worktrees: [
        worktree("/repo", "main", isMain: true),
        worktree("/wt/a", "feat/a"),
        worktree("/wt/a/busy", "feat/busy"),
        worktree("/wt/detached", nil),
        GitWorktree(path: "/wt/e", branchState: .inProgress("feat/e"), head: "1", isMain: false),
        worktree("/wt/gone", "feat/gone", isPrunable: true),
      ],
      localBranches: ["feat/e", "feat/busy", "feat/c", "feat/a", "main", "feat/gone"].map(branch),
      remoteBranches: ["feat/c", "feat/d"].map(originBranch),
      tabs: [tab("/wt/a/busy/src")])

    let list = WorktreeBranchListBuilder.build(input)

    XCTAssertEqual(list.main?.path, "/repo")
    XCTAssertEqual(list.items.first?.name, "feat/e")
    XCTAssertEqual(list.items.first?.key, .local("feat/e"))
    XCTAssertEqual(
      list.items.map(\.tier),
      [.unoccupied, .unoccupied, .unoccupied, .notCheckedOut, .notCheckedOut, .occupied])
    XCTAssertEqual(
      list.items.map(\.destination),
      [
        .directory(path: "/wt/e"), .directory(path: "/wt/a"), .directory(path: "/wt/detached"),
        .localBranch(name: "feat/c"),
        .remoteBranch(
          GitRemoteBranchRef(remote: "origin", branch: "feat/d"), existingWorktree: nil),
        .directory(path: "/wt/a/busy"),
      ])
  }

  func testItemCarriesTheFactsOfItsOwnWorktreeAndBranch() throws {
    let counts = GitWorktreeStatusCounts(modified: 2, untracked: 1)
    var input = WorktreeBranchListBuilder.Input(
      worktrees: [worktree("/repo", "main", isMain: true), worktree("/wt/a", "feat/a")],
      localBranches: [
        GitBranch(name: "feat/a", relativeDate: "1d", upstream: behindOrigin("feat/a", by: 3))
      ],
      remoteBranches: ["feat/d"].map(originBranch),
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

  func testTabInCombiningSlashSubdirectoryMarksWorktreeOccupied() throws {
    let input = WorktreeBranchListBuilder.Input(
      worktrees: [
        worktree("/repo", "main", isMain: true),
        worktree("/g/orbe", "feat/a"),
        worktree("/g/orbe\u{0600}", "feat/b"),
      ],
      localBranches: ["main", "feat/a", "feat/b"].map(branch),
      tabs: [
        tab("/g/orbe/\u{0301}wt/feat-x", state: "working"),
        tab("/g/orbe\u{0600}/wt/feat-x", state: "waiting"),
      ])

    let items = WorktreeBranchListBuilder.build(input).items
    let extendItem = try XCTUnwrap(items.first { $0.path == "/g/orbe" })
    XCTAssertEqual(extendItem.tier, .occupied)
    XCTAssertEqual(extendItem.agentStateKind, .working)

    let prependItem = try XCTUnwrap(items.first { $0.path == "/g/orbe\u{0600}" })
    XCTAssertEqual(prependItem.tier, .occupied)
    XCTAssertEqual(prependItem.agentStateKind, .waiting)

    let mismatched = WorktreeBranchListBuilder.build(
      WorktreeBranchListBuilder.Input(
        worktrees: [worktree("/repo", "main", isMain: true), worktree("/g/orbe", "feat/a")],
        localBranches: ["main", "feat/a"].map(branch),
        tabs: [tab("/g/orbe\u{0600}/wt/feat-x", state: "waiting")]))
    XCTAssertEqual(mismatched.items.first { $0.path == "/g/orbe" }?.tier, .unoccupied)
  }

  func testSlashedRemoteBranchesDeduplicateAndAttachWorktreesByLocalBranchName() {
    let input = WorktreeBranchListBuilder.Input(
      worktrees: [
        worktree("/repo", "main", isMain: true),
        worktree("/wt/feat-e", "feat/e"),
      ],
      localBranches: ["main", "feat/c", "upstream/feat/d"].map(branch),
      remoteBranches: [
        GitRemoteBranch(remote: "team/upstream", branch: "feat/c", relativeDate: "1d"),
        GitRemoteBranch(remote: "team/upstream", branch: "feat/d", relativeDate: "1d"),
        GitRemoteBranch(remote: "team/upstream", branch: "release/HEAD", relativeDate: "1d"),
        GitRemoteBranch(remote: "team/upstream", branch: "feat/e", relativeDate: "1d"),
      ])

    let items = WorktreeBranchListBuilder.build(input).items
    let remoteItems = items.filter {
      if case .remote = $0.key { true } else { false }
    }

    XCTAssertEqual(
      remoteItems.map(\.name),
      ["team/upstream/feat/d", "team/upstream/release/HEAD", "team/upstream/feat/e"])
    XCTAssertEqual(
      remoteItems.map(\.destination),
      [
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "feat/d"), existingWorktree: nil),
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD"),
          existingWorktree: nil),
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "feat/e"),
          existingWorktree: "/wt/feat-e"),
      ])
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

  private func originBranch(_ name: String) -> GitRemoteBranch {
    GitRemoteBranch(remote: "origin", branch: name, relativeDate: "1d")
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
