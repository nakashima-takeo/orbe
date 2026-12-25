import OrbeTestSupport
import XCTest

@testable import Orbe

/// worktree の占有（`WorktreeCleanClassifier.occupancies`）。
extension WorktreeCleanClassifierTests {

  /// 子ディレクトリにいるタブも占有。判定はパス構成要素単位で、文字列 prefix ではない。
  func testOccupancyMatchesChildDirectoryButNotSiblingPrefix() {
    let map = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/a/foo"],
      from: [.tab(cwd: "/a/foo/src/deep", agentState: nil)])
    XCTAssertNotNil(map["/a/foo"], "子ディレクトリは占有")

    let sibling = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/a/foo"], from: [.tab(cwd: "/a/foobar", agentState: nil)])
    XCTAssertTrue(sibling.isEmpty, "接頭辞が一致するだけの兄弟は占有ではない")
  }

  /// 入れ子の worktree では、内側にあるものが外側も占有する（外側を消すと内側もディレクトリごと消える）。外側にある
  /// ものは内側を占有しない。
  func testOccupancyOfANestedWorktreeAlsoOccupiesTheOuterOne() {
    let paths = ["/a/outer", "/a/outer/wt/inner"]
    let inside = WorktreeCleanClassifier.occupancies(
      worktreePaths: paths, from: [.tab(cwd: "/a/outer/wt/inner/src", agentState: nil)])
    XCTAssertEqual(Set(inside.keys), Set(paths))

    let outside = WorktreeCleanClassifier.occupancies(
      worktreePaths: paths, from: [.tab(cwd: "/a/outer/src", agentState: nil)])
    XCTAssertEqual(Set(outside.keys), ["/a/outer"])
  }

  /// symlink（macOS の `/var` → `/private/var`）を解決してから突き合わせる。
  /// OSC 7 が報告する pwd と `git worktree list` のパスは素では一致しないことがある。未保存の文書のファイルは、もう無いことがある。
  func testOccupancyResolvesSymlinks() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("wt")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.path
    let resolved = String(cString: realpath(path, nil))
    XCTAssertNotEqual(resolved, path, "前提: 2 つの書き方が symlink 越しに同じ場所を指す")

    for occupancy in [
      WorktreeOccupancy.tab(cwd: resolved, agentState: nil),
      .unsavedDocument(path: resolved + "/gone.txt"),
    ] {
      let map = WorktreeCleanClassifier.occupancies(worktreePaths: [path], from: [occupancy])
      XCTAssertEqual(map[path], occupancy)
    }
  }

  /// 同じ worktree に複数タブが居たら waiting > working > done で 1 つに畳む。
  func testOccupancyFoldsByAgentPriority() {
    let map = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/wt/x"],
      from: [
        .tab(cwd: "/wt/x", agentState: "done"),
        .tab(cwd: "/wt/x/sub", agentState: "waiting"),
        .tab(cwd: "/wt/x", agentState: "working"),
      ])
    XCTAssertEqual(map["/wt/x"]?.agentState, "waiting")
  }
}
