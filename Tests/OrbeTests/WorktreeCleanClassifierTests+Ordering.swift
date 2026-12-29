import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {

  func testRowsAreOrderedByGroup() {
    let rows = classify(
      WorktreeCleanFacts(path: "/repo", branch: "main", isMain: true, openPR: .none),
      WorktreeCleanFacts(
        path: "/wt/dirty", branch: "a", track: .gone,
        openPR: .none, status: GitWorktreeStatusCounts(modified: 1, untracked: 0), operation: .none,
        submoduleCommits: 0, unreferencedCommits: 0),
      WorktreeCleanFacts(
        path: "/wt/safe", branch: "b", track: .gone, openPR: .none, status: clean,
        containment: .patchEquivalent(target: "main"),
        operation: .none, submoduleCommits: 0, unreferencedCommits: 0))
    XCTAssertEqual(rows.map(\.name), ["safe", "dirty", "repo"], "safe → caution → inUse の群順")
    XCTAssertEqual(WorktreeCleanClassifier.candidateCount(rows), 1, "候補件数は safe 群から導く")
  }

  func testMetaIsTheBranchName() {
    XCTAssertEqual(
      row(WorktreeCleanFacts(path: "/wt/x", branch: "feat/x", openPR: .none)).meta, "feat/x")
    XCTAssertEqual(
      row(WorktreeCleanFacts(path: "/wt/x", openPR: .none)).meta, "/wt/x", "detached はパスへ落とす")
  }
}
