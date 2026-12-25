import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {

  func testReachableRowIsSafeAndClaimsOnRemoteNotMerged() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/flow", branch: "feat/flow", upstream: "origin/feat/flow", track: .gone,
        openPR: .none, status: clean, containment: .reachable(mergedInto: nil), operation: .none))
    XCTAssertEqual(r.group, .safe)
    XCTAssertEqual(r.chips, [.onRemote, .gone])
    XCTAssertFalse(
      r.vocabulary.contains {
        if case .mergedInto = $0 { return true }
        return false
      }, "到達性だけの行に merged を名乗らせない")
    XCTAssertFalse(r.vocabulary.contains(.unpushed), "コミットは remote に残るので完全喪失の警告も出さない")
  }

  func testReachableAncestorStillClaimsMergedInto() {
    let r = row(
      WorktreeCleanFacts(
        path: "/wt/old", branch: "feat/old", upstream: "origin/feat/old", track: .gone,
        openPR: .none, status: clean, containment: .reachable(mergedInto: "main"), operation: .none)
    )
    XCTAssertEqual(r.group, .safe)
    XCTAssertEqual(r.chips, [.mergedInto("main"), .gone])
  }

  func testMergedPRDropsTheSameTargetAndDemotesAnotherTarget() {
    let facts = { (target: String) in
      WorktreeCleanFacts(
        path: "/wt/x", branch: "big/x", upstream: "origin/big/x", track: .gone,
        closedPR: WorktreeCleanPR(number: 123, isMerged: true, base: "develop"),
        openPR: .none, status: self.clean, containment: .patchEquivalent(target: target),
        operation: .none)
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

  func testOnRemoteStandsOnEitherProofAndYieldsToMerged() {
    let synced = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x", openPR: .none, status: clean,
        containment: nil, operation: .none))
    XCTAssertEqual(
      synced.vocabulary.filter { $0 == .onRemote }, [.onRemote], "upstream 一致だけでも 1 枚立つ")

    let both = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x", openPR: .none, status: clean,
        containment: .reachable(mergedInto: nil), operation: .none))
    XCTAssertEqual(
      both.vocabulary.filter { $0 == .onRemote }, [.onRemote], "両方立っても重ならない")

    let mergedPR = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x",
        closedPR: WorktreeCleanPR(number: 142, isMerged: true, base: "main"), openPR: .none,
        status: clean, containment: nil, operation: .none))
    XCTAssertFalse(mergedPR.vocabulary.contains(.onRemote), "PR merged の行でも重ねない")
  }

  func testUnverifiedChipRaisesWhenAnySafetyFactIsMissing() {
    let status = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: nil,
        containment: .patchEquivalent(target: "main"), operation: .none))
    XCTAssertEqual(status.group, .caution)
    XCTAssertTrue(status.vocabulary.contains(.unverified))

    let operation = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", track: .gone, openPR: .none, status: clean,
        containment: .patchEquivalent(target: "main"), operation: .unknown))
    XCTAssertEqual(operation.group, .caution)
    XCTAssertTrue(operation.vocabulary.contains(.unverified))

    let containment = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", upstream: "origin/feat/x", track: .gone, openPR: .none,
        status: clean, containment: nil, operation: .none))
    XCTAssertEqual(containment.group, .caution)
    XCTAssertEqual(
      containment.chips, [.gone, .unverified], "件数を名乗れないので独自コミットの語は出さない")
  }

  func testUnverifiedDoesNotCountTheWorkingTreeOnPrunableRows() {
    let verified = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", isPrunable: true, openPR: .open(139),
        containment: .patchEquivalent(target: "main")))
    XCTAssertEqual(verified.group, .caution, "open PR が安全群入りを塞ぐ")
    XCTAssertFalse(
      verified.vocabulary.contains(.unverified), "status nil・操作 unknown でも prunable は数えない")

    let missing = row(
      WorktreeCleanFacts(path: "/wt/x", branch: "feat/x", isPrunable: true, openPR: .open(139)))
    XCTAssertTrue(missing.vocabulary.contains(.unverified), "取り込み判定の欠落だけは prunable でも立つ")
  }
}
