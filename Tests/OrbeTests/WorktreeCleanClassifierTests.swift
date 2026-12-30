import XCTest

@testable import Orbe

final class WorktreeCleanClassifierTests: OrbeTestCase {

  let clean = GitWorktreeStatusCounts(modified: 0, untracked: 0)

  func classify(_ facts: WorktreeCleanFacts...) -> [CleanRow] {
    WorktreeCleanClassifier.classify(facts)
  }

  func row(_ facts: WorktreeCleanFacts) -> CleanRow {
    WorktreeCleanClassifier.classify([facts])[0]
  }

  func testGoneWithOwnCommitsStaysCaution() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/wt-path-template", branch: "ship/wt", upstream: "origin/ship/wt",
        track: .gone,
        closedPR: WorktreeCleanPR(number: 120, isMerged: false, base: "main"), openPR: .none,
        status: clean,
        containment: .unmerged(count: 6), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(r.group, .caution)
    XCTAssertEqual(r.chips, [.ownCommits(6), .gone])
    XCTAssertEqual(r.lossNotes, [.ownCommits(6)], "黄ピルの行は下部プレビューに損失の内訳を書く")
  }

  func testMergedPRPassingEveryCheckIsSafe() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/dispatch-delete", branch: "feat/dispatch-delete", upstream: "origin/x",
        closedPR: WorktreeCleanPR(number: 142, isMerged: true, base: "main"), openPR: .none,
        status: clean,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(r.group, .safe)
    XCTAssertEqual(r.chips, [.mergedPR(142, base: "main")])
    XCTAssertEqual(r.vocabulary, [.mergedPR(142, base: "main")])
    XCTAssertTrue(r.deletesBranchImplicitly)
  }

  func testDirtyFallsToCaution() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/diff-panel", branch: "fix/diff-panel", upstream: "origin/fix/diff-panel",
        track: .gone,
        openPR: .none, status: GitWorktreeStatusCounts(modified: 2, untracked: 3),
        containment: .patchEquivalent(target: "main"),
        operation: .none, submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(r.group, .caution)
    XCTAssertEqual(
      r.chips, [.uncommitted(2), .mergedInto("main")], "軸A + 軸B から 1 枚ずつ")
    XCTAssertEqual(
      r.lossNotes, [.uncommitted(2), .untracked(3)], "ピルから溢れた損失は内訳へ回る")
  }

  func testInProgressOperationKeepsRowOutOfSafe() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/mid-rebase", branch: "feat/mid", upstream: "origin/feat/mid",
        track: .gone, openPR: .none, status: clean,
        containment: .patchEquivalent(target: "main"), operation: .inProgress(.rebase),
        submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(r.group, .caution, "status が空でも停止中の操作は安全確認を落とす")
    XCTAssertEqual(r.chips, [.inProgress(.rebase), .mergedInto("main")])
  }

  @MainActor
  func testDeletionUsesTheBranchTipAndDiscardsTheChoiceWhenItBecomesUnknown() throws {
    let worktree = GitWorktree(
      path: "/wt/topic", branchState: .inProgress("topic"), head: "detached", isMain: false)
    let probe = WorktreeCleanProbe(
      status: clean, containment: .reachable(mergedInto: nil), operation: .inProgress(.bisect),
      submoduleCommits: 0, unreferencedCommits: 0)
    var input = WorktreeCleanClassifier.Input(
      worktrees: [worktree],
      localBranches: [GitBranch(name: "topic", relativeDate: "", upstream: nil, oid: "tip")],
      branchPRStates: ["topic": .loaded([])], probes: [worktree.path: probe])
    let model = WorktreeCleanModel()
    model.apply(rows: WorktreeCleanClassifier.rows(input))
    model.toggleAtCursor()
    model.chooseBranch(.delete)
    let request = try XCTUnwrap(model.requests().first)
    XCTAssertTrue(request.deleteBranch)
    XCTAssertEqual(request.head, "tip")
    XCTAssertEqual(request.operation, .inProgress(.bisect))

    input.worktrees[0].isPrunable = true
    input.probes[worktree.path]?.operation = .unknown
    input.localBranches = []
    model.apply(rows: WorktreeCleanClassifier.rows(input))
    let row = try XCTUnwrap(model.cursorRow)
    XCTAssertEqual(row.group, .caution)
    XCTAssertTrue(row.chips.contains(.unverified))
    XCTAssertTrue(model.isChecked(row))
    XCTAssertFalse(model.canChooseBranch(row))
    model.chooseBranch(.delete)
    let unverified = try XCTUnwrap(model.requests().first)
    XCTAssertFalse(unverified.deleteBranch)
    XCTAssertTrue(unverified.head.isEmpty)

    input.worktrees = [
      GitWorktree(path: worktree.path, branch: "topic", head: "checked-out", isMain: false)
    ]
    XCTAssertEqual(WorktreeCleanClassifier.rows(input).first?.head, "checked-out")
    input.localBranches = [
      GitBranch(name: "topic", relativeDate: "", upstream: nil, oid: "new-tip")
    ]
    XCTAssertEqual(WorktreeCleanClassifier.rows(input).first?.head, "new-tip")
  }

  func testPrunableIsSafeWithoutProbingTheWorkingTree() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/render-batching", branch: "perf/render-batching", isPrunable: true,
        upstream: "origin/perf/render-batching", track: .gone,
        openPR: .none, containment: .patchEquivalent(target: "main"), operation: .none,
        submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(r.group, .safe)
    XCTAssertEqual(
      r.chips, [.prunable, .mergedInto("main")], "軸A + 軸B のピル 1 枚ずつ")
    XCTAssertFalse(r.deletesBranchImplicitly, "消えるのは登録だけ。ブランチには触らない")
  }

  func testPrunableIsNotSafeWhileCommitsAreLeftInItsRegistration() {
    func check(_ submodules: Int?, _ unreferenced: Int?, _ chips: [CleanChip], line: UInt = #line) {
      let r = row(
        WorktreeCleanFacts(
          path: "/wt/x", isPrunable: true, openPR: .none,
          containment: .patchEquivalent(target: "main"), operation: .none,
          submoduleCommits: submodules,
          unreferencedCommits: unreferenced))
      XCTAssertEqual(r.group, .caution, line: line)
      XCTAssertEqual(r.chips, chips, line: line)
    }
    check(2, 0, [.submoduleCommits(2), .prunable])
    check(0, 2, [.prunable, .ownCommits(2)])
    check(nil, 0, [.prunable, .unverified])
    check(0, nil, [.prunable, .unverified])
  }

  func testLockedFallsToCaution() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/held", branch: "feat/held", lockReason: "USB", track: .gone, openPR: .none,
        status: clean,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(r.group, .caution)
    XCTAssertTrue(r.chips.contains(.locked), "軸C で唯一ピルになる語")
  }

  func testMainWorktreeIsInUse() {
    let r = row(WorktreeCleanFacts(path: "/repo", branch: "main", isMain: true, openPR: .none))
    XCTAssertEqual(r.group, .inUse)
    XCTAssertEqual(r.chips, [.mainWorktree])
  }

  func testOccupiedWorktreeNamesTheAgentState() {
    func chips(_ state: String?) -> [CleanChip] {
      row(
        WorktreeCleanFacts(
          path: "/wt/agent-hooks", branch: "feature/agent-hooks", track: .gone,
          openPR: .none, containment: .patchEquivalent(target: "main"),
          occupancy: .tab(cwd: "/wt/agent-hooks", agentState: state))
      ).chips
    }
    XCTAssertEqual(chips("working"), [.agentWorking])
    XCTAssertEqual(chips("waiting"), [.agentWaiting])
    XCTAssertEqual(chips("done"), [.tabOpen])
    XCTAssertEqual(chips(nil), [.tabOpen], "素のシェルでもタブが開いていれば使用中")
  }

  func testUnsavedDocumentsAndJobsKeepAnOtherwiseSafeWorktreeInUse() {
    let occupancies: [(WorktreeOccupancy, CleanChip)] = [
      (.unsavedDocument(path: "/wt/x/a.txt"), .unsavedDocument), (.job(path: "/wt/x"), .usedByJob),
    ]
    for (occupancy, chip) in occupancies {
      let r = row(
        WorktreeCleanFacts(
          path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: clean,
          containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
          unreferencedCommits: 0,
          occupancy: occupancy))
      XCTAssertEqual(r.group, .inUse)
      XCTAssertEqual(r.chips, [chip], "消せない理由が行に出る")
    }
  }

  func testNoHintStaysCaution() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/plain", branch: "feat/plain", upstream: "origin/plain", openPR: .none,
        status: clean,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(r.group, .caution)
    XCTAssertEqual(r.chips, [.mergedInto("main")])
  }

  func testAxisBPrefersTheLoudestLoss() {
    let unpushed = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", openPR: .none, status: clean, containment: nil))
    XCTAssertEqual(unpushed.chips.first, .unpushed)

    let openPR = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", openPR: .open(139), status: clean, containment: nil))
    XCTAssertEqual(openPR.chips.first, .openPR(139), "レビュー中の PR は未 push より先に名乗る")

    let ownCommits = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", openPR: .open(139), status: clean,
        containment: .unmerged(count: 3)))
    XCTAssertEqual(ownCommits.chips.first, .ownCommits(3), "失うコミットが最優先")
  }

  func testRemoteAheadReadsTheTrackField() {
    let diverged = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x",
        track: .counts(ahead: 1, behind: 2),
        openPR: .none, status: clean, containment: nil))
    XCTAssertEqual(diverged.chips.first, .remoteAhead(1))
  }

  func testPillsAreCappedAtTwoPreferringLoss() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", lockReason: "USB", upstream: "origin/feat/x",
        track: .gone,
        openPR: .none, status: GitWorktreeStatusCounts(modified: 1, untracked: 0),
        containment: .unmerged(count: 4),
        operation: .none, submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(r.chips.filter(\.isPill).count, 2)
    XCTAssertEqual(r.chips, [.uncommitted(1), .ownCommits(4)])
    XCTAssertEqual(
      r.lossNotes, [.uncommitted(1), .ownCommits(4)],
      "内訳は消える対象を名指す語だけ（`locked` は琥珀でも失うものではない）")
    XCTAssertEqual(
      r.overflowNotes, [.locked, .gone], "上限に載らなかった候補は溢れの受け皿へ回る")
  }

  func testDetachedCautionRowStillCarriesItsLossNotes() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/x", openPR: .none, status: GitWorktreeStatusCounts(modified: 2, untracked: 3),
        operation: .inProgress(.rebase), submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(r.group, .caution)
    XCTAssertNil(r.branch)
    XCTAssertEqual(
      r.chips,
      [.inProgress(.rebase), .unverified],
      "detached でも取り込み判定は oid で問うので、確かめられなかった事実が名乗る")
    XCTAssertEqual(
      r.lossNotes, [.inProgress(.rebase), .uncommitted(2), .untracked(3)],
      "ピルから溢れた untracked も内訳に出る")
  }

  func testCappedPillsSurviveAsOverflow() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/session-restore", branch: "feat/session-restore", lockReason: "USB",
        openPR: .none, status: clean, containment: .patchEquivalent(target: "main"),
        operation: .inProgress(.rebase), submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(r.chips, [.inProgress(.rebase), .locked], "右クラスタは loss を優先した 2 枚")
    XCTAssertEqual(r.lossNotes, [.inProgress(.rebase)])
    XCTAssertEqual(r.overflowNotes, [.mergedInto("main")])
    XCTAssertFalse(
      r.lossNotes.contains(.locked), "locked は消えないので `〜も消えます` には入れない")
  }
}
