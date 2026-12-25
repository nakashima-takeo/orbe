import XCTest

@testable import Orbe

/// 分類器の出力の**並びと件数**、および行の meta 列。群順（safe → caution → inUse）は画面の
/// 見出しの並びそのもので、左レールの `掃除` の件数もここから導かれる。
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

  /// clean 画面の meta 列は**ブランチ名だけ**（パスは Branches の一覧が見せる）。
  func testMetaIsTheBranchName() {
    XCTAssertEqual(
      row(WorktreeCleanFacts(path: "/wt/x", branch: "feat/x", openPR: .none)).meta, "feat/x")
    XCTAssertEqual(
      row(WorktreeCleanFacts(path: "/wt/x", openPR: .none)).meta, "/wt/x", "detached はパスへ落とす")
  }
}
