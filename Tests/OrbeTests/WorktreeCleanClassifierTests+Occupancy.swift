import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {

  func testOccupancyMatchesChildDirectoryButNotSiblingPrefix() {
    let map = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/a/foo"],
      from: [.tab(cwd: "/a/foo/src/deep", agentState: nil)])
    XCTAssertNotNil(map["/a/foo"], "子ディレクトリは占有")

    let sibling = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/a/foo"], from: [.tab(cwd: "/a/foobar", agentState: nil)])
    XCTAssertTrue(sibling.isEmpty, "接頭辞が一致するだけの兄弟は占有ではない")
  }

  func testOccupancyOfANestedWorktreeAlsoOccupiesTheOuterOne() {
    let paths = ["/a/outer", "/a/outer/wt/inner"]
    let inside = WorktreeCleanClassifier.occupancies(
      worktreePaths: paths, from: [.tab(cwd: "/a/outer/wt/inner/src", agentState: nil)])
    XCTAssertEqual(Set(inside.keys), Set(paths))

    let outside = WorktreeCleanClassifier.occupancies(
      worktreePaths: paths, from: [.tab(cwd: "/a/outer/src", agentState: nil)])
    XCTAssertEqual(Set(outside.keys), ["/a/outer"])
  }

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
