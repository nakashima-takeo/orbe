import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {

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

    let branchTip = row(
      WorktreeCleanFacts(
        path: "/wt/x", branch: "feat/x", hasVerifiedBranchTip: false, track: .gone, openPR: .none,
        status: clean, containment: .patchEquivalent(target: "main"), operation: .none,
        submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(branchTip.group, .caution)
    XCTAssertTrue(branchTip.vocabulary.contains(.unverified))
  }

  func testPrunableRowsRequireVerifiedOperationsAndContainment() {
    func classifyRegistration(
      _ operation: GitWorktreeOperationState,
      containment: GitBranchContainment? = .reachable(mergedInto: nil)
    ) -> CleanRow {
      row(
        WorktreeCleanFacts(
          path: "/wt/x", branch: "feat/x", isPrunable: true, openPR: .none,
          containment: containment, operation: operation, submoduleCommits: 0,
          unreferencedCommits: 0))
    }

    XCTAssertEqual(classifyRegistration(.none).group, .safe)
    let unknown = classifyRegistration(.unknown)
    XCTAssertEqual(unknown.group, .caution)
    XCTAssertTrue(unknown.vocabulary.contains(.unverified))
    let missing = classifyRegistration(.none, containment: nil)
    XCTAssertEqual(missing.group, .caution)
    XCTAssertTrue(missing.vocabulary.contains(.unverified))
    for operation in [GitWorktreeOperation.rebase, .bisect, .merge, .cherryPick] {
      let stopped = classifyRegistration(.inProgress(operation))
      XCTAssertEqual(stopped.group, .caution)
      XCTAssertTrue(stopped.vocabulary.contains(.inProgress(operation)))
      XCTAssertFalse(stopped.vocabulary.contains(.unverified))
    }
  }
}
