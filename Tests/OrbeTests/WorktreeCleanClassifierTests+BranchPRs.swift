import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {

  func testOpenAndClosedFactsCoexistFromOneFetch() {
    let r = branchPRRow([pr(300, "OPEN"), pr(200, "MERGED", base: "develop"), pr(100, "CLOSED")])
    XCTAssertEqual(r.group, .caution, "open PR が居る限り安全群に入らない")
    XCTAssertEqual(r.chips.first, .openPR(300))
    XCTAssertTrue(r.vocabulary.contains(.mergedPR(200, base: "develop")), "closed 側は最新の非 OPEN")
  }

  func testEachRowTakesOnlyItsOwnBranchList() {
    let rows = WorktreeCleanClassifier.rows(
      WorktreeCleanClassifier.Input(
        worktrees: [
          GitWorktree(path: "/wt/x", branch: "feat/x", head: "aaa", isMain: false),
          GitWorktree(path: "/wt/y", branch: "feat/y", head: "bbb", isMain: false),
        ],
        branchPRStates: [
          "feat/x": .loaded([pr(10, "OPEN")]),
          "feat/y": .loaded([pr(20, "MERGED", base: "develop", head: "feat/y")]),
        ]))
    let x = rows.first { $0.name == "x" }!
    let y = rows.first { $0.name == "y" }!
    XCTAssertEqual(x.chips.first, .openPR(10), "feat/x は自分の open PR だけを拾う")
    XCTAssertFalse(x.vocabulary.contains(.mergedPR(20, base: "develop")), "隣のブランチの PR は拾わない")
    XCTAssertTrue(y.vocabulary.contains(.mergedPR(20, base: "develop")), "feat/y は自分の PR を拾う")
    XCTAssertFalse(y.vocabulary.contains(.openPR(10)), "隣のブランチの PR は拾わない")
  }

  func testFetchingHeadIsNeitherSafeNorReady() {
    let r = branchPRRow(state: .fetching)
    XCTAssertEqual(r.group, .caution, "確かめていない PR 軸は安全確認を落とす")
    XCTAssertFalse(r.isReady, "揃っていない行は選べない")
    XCTAssertFalse(r.vocabulary.contains(.unverified), "取得中はチップを立てない（グリフが語る）")
  }

  func testFailedHeadFallsToCautionWithTheUnverifiedChip() {
    let r = branchPRRow(state: .failed)
    XCTAssertEqual(r.group, .caution)
    XCTAssertTrue(r.isReady, "決着はついているので手で選べる")
    XCTAssertTrue(r.vocabulary.contains(.unverified), "情報取得に失敗したことを見せる")
  }

  func testVerifiedEmptyHeadIsSafeAndReady() {
    let r = branchPRRow()
    XCTAssertEqual(r.group, .safe)
    XCTAssertTrue(r.isReady)
    XCTAssertFalse(r.vocabulary.contains(.unverified))
  }

  func testDetachedRowNeverWaitsForThePRAxis() {
    let rows = WorktreeCleanClassifier.rows(
      WorktreeCleanClassifier.Input(
        worktrees: [GitWorktree(path: "/wt/d", branch: nil, head: "ccc", isMain: false)],
        probes: [
          "/wt/d": WorktreeCleanProbe(
            status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
            containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
            unreferencedCommits: 0)
        ]))
    XCTAssertTrue(rows[0].isReady, "確認対象が無いので待つものが無い")
  }

  func testProbingRowIsNotReady() {
    let r = branchPRRow(probing: true)
    XCTAssertFalse(r.isReady, "実測が未着地の行は選べない")
  }

  func testProbingRowDoesNotClaimAFailedLookup() {
    let probing = branchPRRow(containment: nil, probing: true)
    XCTAssertFalse(probing.vocabulary.contains(.unverified), "着地の前に失敗を名乗らない")
    let landed = branchPRRow(containment: nil)
    XCTAssertTrue(landed.vocabulary.contains(.unverified), "着地して nil なら失敗として見せる")
  }

  func testBranchMissingFromTheStatesFallsBackToFetching() {
    let rows = WorktreeCleanClassifier.rows(
      WorktreeCleanClassifier.Input(
        worktrees: [GitWorktree(path: "/wt/x", branch: "feat/x", head: "aaa", isMain: false)],
        branchPRStates: [:],
        probes: [
          "/wt/x": WorktreeCleanProbe(
            status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
            containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
            unreferencedCommits: 0)
        ]))
    XCTAssertEqual(rows[0].group, .caution, "状態の無いブランチを確かめ済みと読まない")
    XCTAssertFalse(rows[0].isReady)
  }

  func testExtraContainmentTargetsFollowTheSamePRSelectionAsRows() {
    let worktrees = [
      GitWorktree(path: "/repo", branch: "main", head: "m", isMain: true),
      GitWorktree(path: "/wt/x", branch: "feat/x", head: "a", isMain: false),
      GitWorktree(path: "/wt/y", branch: "feat/y", head: "b", isMain: false),
      GitWorktree(path: "/wt/d", branch: nil, head: "c", isMain: false),
    ]
    let remotes: Set<String> = ["origin/main", "origin/develop"]

    XCTAssertEqual(
      WorktreeCleanClassifier.extraContainmentTargets(
        worktrees: worktrees,
        branchPullRequests: ["feat/x": [pr(1, "MERGED", base: "develop")]],
        remoteBranchNames: remotes, defaultBranch: "origin/main"),
      ["/wt/x": ["origin/develop"]], "MERGED × 実在 × 非既定の base だけが比較先になる")

    XCTAssertEqual(
      WorktreeCleanClassifier.extraContainmentTargets(
        worktrees: worktrees,
        branchPullRequests: [
          "feat/x": [pr(3, "CLOSED", base: "develop"), pr(2, "MERGED", base: "develop")]
        ],
        remoteBranchNames: remotes, defaultBranch: "origin/main"),
      [:], "最新の非 OPEN が CLOSED なら base を信じない（rows() の closedPR 選択と同一）")

    XCTAssertEqual(
      WorktreeCleanClassifier.extraContainmentTargets(
        worktrees: worktrees,
        branchPullRequests: ["feat/x": [pr(4, "MERGED", base: "main")]],
        remoteBranchNames: remotes, defaultBranch: "origin/main"),
      [:], "既定と同名の base は足さない（既定が既にリストにいる）")

    XCTAssertEqual(
      WorktreeCleanClassifier.extraContainmentTargets(
        worktrees: worktrees,
        branchPullRequests: ["feat/x": [pr(5, "MERGED", base: "release/1.0")]],
        remoteBranchNames: remotes, defaultBranch: "origin/main"),
      [:], "origin/<base> がローカルに実在しなければ入口で落とす（証明はローカル）")

    XCTAssertEqual(
      WorktreeCleanClassifier.extraContainmentTargets(
        worktrees: worktrees,
        branchPullRequests: [
          "main": [pr(6, "MERGED", base: "develop", head: "main")],
          "feat/y": [pr(7, "MERGED", base: "develop", head: "feat/y")],
        ],
        remoteBranchNames: remotes, defaultBranch: "origin/main"),
      ["/wt/y": ["origin/develop"]], "main worktree と detached は対象外")
  }

  private func pr(
    _ number: Int, _ state: String, base: String = "main", head: String = "feat/x"
  ) -> GitHubBranchPR {
    GitHubBranchPR(
      number: number, headRefName: head, state: state, baseRefName: base,
      headRepository: GitHubRepoName(nameWithOwner: "o/r"))
  }

  private func branchPRRow(_ prs: [GitHubBranchPR]) -> CleanRow {
    branchPRRow(state: .loaded(prs))
  }

  private func branchPRRow(
    state: BranchPRState = .loaded([]),
    containment: GitBranchContainment? = .patchEquivalent(target: "main"),
    track: GitUpstreamTrack? = .gone, probing: Bool = false
  ) -> CleanRow {
    let rows = WorktreeCleanClassifier.rows(
      WorktreeCleanClassifier.Input(
        worktrees: [
          GitWorktree(path: "/repo", branch: "main", head: "m", isMain: true),
          GitWorktree(path: "/wt/x", branch: "feat/x", head: "aaa", isMain: false),
        ],
        localBranches: [
          GitBranch(
            name: "feat/x", relativeDate: "1d",
            upstream: GitUpstream(
              short: "origin/feat/x", ref: "refs/remotes/origin/feat/x", remote: "origin",
              remoteRef: "refs/heads/feat/x", track: track))
        ],
        branchPRStates: ["feat/x": state],
        probes: [
          "/wt/x": WorktreeCleanProbe(
            status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
            containment: containment, operation: .none, submoduleCommits: 0, unreferencedCommits: 0)
        ],
        probingPaths: probing ? ["/wt/x"] : []))
    return rows.first { $0.name == "x" }!
  }
}
