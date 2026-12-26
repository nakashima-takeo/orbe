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

  func testOccupancyMatchesCombiningSlashSubdirectories() {
    let extend = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/g/orbe"],
      from: [.tab(cwd: "/g/orbe/\u{0301}wt/feat-x", agentState: "working")])
    XCTAssertEqual(
      extend["/g/orbe"], .tab(cwd: "/g/orbe/\u{0301}wt/feat-x", agentState: "working"))

    let prepend = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/g/orbe\u{0600}"],
      from: [.unsavedDocument(path: "/g/orbe\u{0600}/wt/feat-x/a.swift")])
    XCTAssertEqual(
      prepend["/g/orbe\u{0600}"], .unsavedDocument(path: "/g/orbe\u{0600}/wt/feat-x/a.swift"))

    let sibling = WorktreeCleanClassifier.occupancies(
      worktreePaths: ["/g/orbe"],
      from: [.job(path: "/g/orbe\u{0600}/wt/feat-x")])
    XCTAssertTrue(sibling.isEmpty)
  }
}
