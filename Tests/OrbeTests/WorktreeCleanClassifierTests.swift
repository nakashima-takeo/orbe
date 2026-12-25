import XCTest

@testable import Orbe

/// worktree の 3 群への振り分けと 3 軸の語彙（純粋関数）。**「要らないの推定」と「消して安全か」が
/// 別レイヤ**で、安全確認を 1 つでも落とした worktree が safe に入らないことを固定する。
final class WorktreeCleanClassifierTests: OrbeTestCase {

  /// 作業ツリーが clean（安全確認を通る側）。
  let clean = GitWorktreeStatusCounts(modified: 0, untracked: 0)

  func classify(_ facts: WorktreeCleanFacts...) -> [CleanRow] {
    WorktreeCleanClassifier.classify(facts)
  }

  func row(_ facts: WorktreeCleanFacts) -> CleanRow {
    WorktreeCleanClassifier.classify([facts])[0]
  }

  // MARK: - 群の振り分け

  /// Issue #84 の実測ケース: upstream は消えているが独自コミットが残る → **caution**（初期選択に入らない）。
  /// 軸B は損失を隠さない順に選ぶので `独自コミット 6 件` が先。軸A が黙っていて枠が余るので、
  /// 灰の `[gone]` は潰されず 2 枚目に出る。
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

  /// PR が MERGED で安全確認を全部通れば safe。失うものが無いので軸A は何も名乗らない。
  /// merged PR チップが立つ行では、PR のマージ先と同じ相手の証明ピル（`merged → main`）も
  /// `リモート反映済み` も PR チップが含意するので立たない——残る右クラスタは PR チップ 1 枚。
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

  /// 未コミット変更があれば推定が立っていても safe に入らない。件数は軸A の語彙で出る。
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

  /// **status が clean でも rebase 途中なら safe に入らない**（コンフリクトの無い停止点で status は空になる）。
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

  /// 実体が無い（prunable）なら作業ツリーに失うものが無いので、その確認（status・停止中の操作）は
  /// 自動的に満たす。
  func testPrunableIsSafeWithoutProbingTheWorkingTree() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/render-batching", branch: "perf/render-batching", isPrunable: true,
        upstream: "origin/perf/render-batching", track: .gone,
        openPR: .none, containment: .patchEquivalent(target: "main"), submoduleCommits: 0,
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
          containment: .patchEquivalent(target: "main"), submoduleCommits: submodules,
          unreferencedCommits: unreferenced))
      XCTAssertEqual(r.group, .caution, line: line)
      XCTAssertEqual(r.chips, chips, line: line)
    }
    check(2, 0, [.submoduleCommits(2), .prunable])
    check(0, 2, [.prunable, .ownCommits(2)])
    check(nil, 0, [.prunable, .unverified])
    check(0, nil, [.prunable, .unverified])
  }

  /// locked は `--force` 1 個では外れないので caution に置く（必ず失敗する初期チェックを作らない）。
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

  /// `agentState` は 3 分岐に開く（working / waiting / それ以外）。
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

  /// エディターに未保存の変更があるか、ジョブが使っている worktree は、ほかの条件がすべて安全でも使用中（消すと、ディスクに無い編集か、
  /// 動いているジョブの作業フォルダを失う）。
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

  /// 推定が 1 つも立たなければ、安全確認を通っていても候補にはしない。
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

  // MARK: - 軸B の語彙と優先順位

  /// upstream が無ければ `未 push · ローカルのみ`。open PR があればそちらが先に立つ。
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

  /// `%(upstream:track)` から先行件数を読む（`[ahead N, behind M]` も拾う）。
  func testRemoteAheadReadsTheTrackField() {
    let diverged = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x",
        track: .counts(ahead: 1, behind: 2),
        openPR: .none, status: clean, containment: nil))
    XCTAssertEqual(diverged.chips.first, .remoteAhead(1))
  }

  /// ピルは軸A + 軸B の最大 2 枚。3 つ以上重なったら loss を優先し、残りは損失の内訳へ回る。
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

  /// **detached の確認行も損失の内訳を持つ。** rebase 停止中の worktree は必ず detached で、
  /// 衝突中は未コミットも untracked も在るので軸A が 3 語競合する——ブランチが無いことを理由に
  /// 内訳を落とすと、取り消せない削除の直前に失うものが画面から落ちる。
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

  /// 上限に載らなかったピル候補は、**損失でなくても**溢れの受け皿へ回る（下部プレビューに出る）。
  /// 受け皿を損失の内訳と兼ねると、`locked` はピルからも内訳からも落ちて画面から消える——
  /// その行が安全群に入れない理由そのものなので、読めなくなると確認群にいる理由が説明されない。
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
