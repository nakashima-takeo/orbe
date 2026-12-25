import XCTest

@testable import Orbe

/// 取り込み判定（`GitBranchContainment`）由来の語彙の出し分け。**証明の種類でラベルが変わる**——
/// patch 等価と「tip を含む比較先のある到達性」は「merged → \<実マージ先\>」が真の主張、
/// 到達性のみは `リモート反映済み` だけを主張する（偽になり得る語は言わない）。
extension WorktreeCleanClassifierTests {

  /// 到達性だけで安全が立った行（統合先が既定ブランチでない git-flow 等）は safe に入り、
  /// `リモート反映済み` を名乗る。**merged は名乗らない**——第0段は「単に完全 push 済みで未マージ」
  /// でも立つため、「取り込み済み」は主張として偽になり得る。
  func testReachableRowIsSafeAndClaimsOnRemoteNotMerged() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/flow", branch: "feat/flow", upstream: "origin/feat/flow", track: .gone,
        openPR: .none, status: clean, containment: .reachable(mergedInto: nil), operation: .none,
        submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(r.group, .safe)
    XCTAssertEqual(r.chips, [.onRemote, .gone])
    XCTAssertFalse(
      r.vocabulary.contains {
        if case .mergedInto = $0 { return true }
        return false
      }, "到達性だけの行に merged を名乗らせない")
    XCTAssertFalse(r.vocabulary.contains(.unpushed), "コミットは remote に残るので完全喪失の警告も出さない")
  }

  /// 既定ブランチが tip を含む行は、到達性の証明でも「merged → main」が真の主張なので従来どおり名乗る。
  func testReachableAncestorStillClaimsMergedInto() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/old", branch: "feat/old", upstream: "origin/feat/old", track: .gone,
        openPR: .none, status: clean, containment: .reachable(mergedInto: "main"), operation: .none,
        submoduleCommits: 0, unreferencedCommits: 0)
    )
    XCTAssertEqual(r.group, .safe)
    XCTAssertEqual(r.chips, [.mergedInto("main"), .gone])
  }

  /// merged PR チップのマージ先と同じ相手の `merged → <X>` は PR チップが含意するので名乗らず、下部プレビューにも
  /// 出ない。違う相手の `merged → <X>` は別の事実なので名乗るが、ピル枠は争わず下部プレビューへ降りる——枠に
  /// 「merged」を 2 枚並べない。どちらでも空いた枠は次の事実（`[gone]`）が埋める。
  func testMergedPRDropsTheSameTargetAndDemotesAnotherTarget() {
    let facts = { (target: String) in
      WorktreeCleanFacts(
        path: "/wt/x", branch: "big/x", upstream: "origin/big/x", track: .gone,
        closedPR: WorktreeCleanPR(number: 123, isMerged: true, base: "develop"),
        openPR: .none, status: self.clean, containment: .patchEquivalent(target: target),
        operation: .none, submoduleCommits: 0, unreferencedCommits: 0)
    }
    let same = row(facts("origin/develop"))
    XCTAssertEqual(same.group, .safe)
    XCTAssertEqual(same.chips, [.mergedPR(123, base: "develop"), .gone])
    XCTAssertEqual(same.overflowNotes, [])
    XCTAssertFalse(same.vocabulary.contains(.mergedInto("develop")))

    let other = row(facts("origin/main"))
    XCTAssertEqual(other.chips, [.mergedPR(123, base: "develop"), .gone])
    XCTAssertEqual(other.overflowNotes, [.mergedInto("main")], "違う相手は下部プレビューに出る")
  }

  /// `リモート反映済み` が立つのは「remote 上にコミットが存在する」という 1 つの事実で、
  /// 到達性の証明（`.reachable(mergedInto: nil)`）と upstream 一致（track が空）のどちらからでも立つ。
  /// **マージ済みの行では立たない**——マージされていれば remote に在ることは含意される。
  func testOnRemoteStandsOnEitherProofAndYieldsToMerged() {
    let synced = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x", openPR: .none, status: clean,
        containment: nil, operation: .none, submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(
      synced.vocabulary.filter { $0 == .onRemote }, [.onRemote], "upstream 一致だけでも 1 枚立つ")

    let both = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x", openPR: .none, status: clean,
        containment: .reachable(mergedInto: nil), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(
      both.vocabulary.filter { $0 == .onRemote }, [.onRemote], "両方立っても重ならない")

    let mergedPR = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x",
        closedPR: WorktreeCleanPR(number: 142, isMerged: true, base: "main"), openPR: .none,
        status: clean, containment: nil, operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertFalse(mergedPR.vocabulary.contains(.onRemote), "PR merged の行でも重ねない")
  }

  // MARK: - HEAD だけが指すコミット

  func testCommitsOnlyTheHeadHoldsAreNamedAsOwnCommits() {
    func detached(_ count: Int?) -> CleanRow {
      row(
        WorktreeCleanFacts(
          path: "/wt/x", openPR: .none, status: clean, containment: .unmerged(count: 5),
          operation: .none, submoduleCommits: 0, unreferencedCommits: count))
    }
    XCTAssertEqual(detached(2).lossNotes, [.ownCommits(2)])
    XCTAssertEqual(detached(0).vocabulary, [], "手元のブランチが持つコミットは失わない")
    XCTAssertEqual(detached(nil).vocabulary, [.unverified])
  }

  func testCommitsMadeAfterLeavingTheBranchKeepTheRowOutOfSafe() {
    func detachedAfterListing(_ containment: GitBranchContainment) -> CleanRow {
      row(
        WorktreeCleanFacts(
          path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: clean,
          containment: containment, operation: .none, submoduleCommits: 0, unreferencedCommits: 2))
    }
    let merged = detachedAfterListing(.patchEquivalent(target: "main"))
    XCTAssertEqual(merged.group, .caution)
    XCTAssertEqual(merged.lossNotes, [.ownCommits(2)])
    XCTAssertEqual(detachedAfterListing(.unmerged(count: 3)).lossNotes, [.ownCommits(5)])
  }

  // MARK: - 判定不能チップ

  /// 安全確認に使う事実（status／停止中の git 操作／取り込み判定）のどれかを確かめられなかった行は
  /// safe に入らず（分からないものを安全と名乗らない）、確認行に判定不能チップが立つ。
  func testUnverifiedChipRaisesWhenAnySafetyFactIsMissing() {
    let status = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: nil,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(status.group, .caution)
    XCTAssertTrue(status.vocabulary.contains(.unverified))

    let operation = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: clean,
        containment: .patchEquivalent(target: "main"), operation: .unknown, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(operation.group, .caution)
    XCTAssertTrue(operation.vocabulary.contains(.unverified))

    let submoduleCommits = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: clean,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: nil,
        unreferencedCommits: 0))
    XCTAssertEqual(submoduleCommits.group, .caution)
    XCTAssertTrue(submoduleCommits.vocabulary.contains(.unverified))

    let unreferencedCommits = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: clean,
        containment: .patchEquivalent(target: "main"), operation: .none, submoduleCommits: 0))
    XCTAssertEqual(unreferencedCommits.group, .caution)
    XCTAssertTrue(unreferencedCommits.vocabulary.contains(.unverified))

    let containment = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x", track: .gone, openPR: .none,
        status: clean, containment: nil, operation: .none, submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertEqual(containment.group, .caution)
    XCTAssertEqual(
      containment.chips, [.gone, .unverified], "件数を名乗れないので独自コミットの語は出さない")
  }

  /// prunable は status / 操作を意図的に問わない（作業ツリーがもう無い）。
  /// 取り込み判定は問う。
  func testUnverifiedDoesNotCountTheWorkingTreeOnPrunableRows() {
    let verified = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", isPrunable: true, openPR: .open(139),
        containment: .patchEquivalent(target: "main"), submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(verified.group, .caution, "open PR が安全群入りを塞ぐ")
    XCTAssertFalse(
      verified.vocabulary.contains(.unverified), "status nil・操作 unknown でも prunable は数えない")

    let missing = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", isPrunable: true, openPR: .open(139), submoduleCommits: 0,
        unreferencedCommits: 0))
    XCTAssertTrue(missing.vocabulary.contains(.unverified), "取り込み判定の欠落は prunable でも立つ")
  }
}
