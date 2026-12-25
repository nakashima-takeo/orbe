import XCTest

@testable import Orbe

extension WorktreeCleanerTests {
  func testWorktreesInsideKeepTheOuterOneUnlessConfirmed() throws {
    try write(".git/info/exclude", ".wt/\n")
    let outer = try addWorktree("out", branch: "out")
    let first = try addWorktree("out/.wt/first", branch: "first")
    try write("a.txt", "edited", in: first.path)
    func delete(_ path: String, confirming inner: Set<String>) throws -> CleanOutcome? {
      try run([
        CleanDeleteRequest(
          path: path, branch: nil, head: "", innerWorktrees: inner, deleteBranch: false)
      ])[path]
    }
    func refused(_ count: Int?) -> CleanOutcome {
      .failed(CleanFailure(step: .innerWorktrees(count), log: ""))
    }
    XCTAssertEqual(try delete(outer.path, confirming: []), refused(1))
    let second = try addWorktree("out/.wt/second", branch: "second")
    XCTAssertEqual(try delete(outer.path, confirming: [first.path]), refused(2))
    XCTAssertTrue(git(["worktree", "remove", "--force", first.path]).isSuccess)
    XCTAssertEqual(try delete(outer.path, confirming: [first.path]), refused(1))
    let link = dir.path + "/link"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outer.path)
    XCTAssertEqual(try delete(link, confirming: [second.path]), refused(nil))
    XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    XCTAssertEqual(
      try delete(outer.path, confirming: [second.path]), .succeeded(branch: nil, pruned: false))
    XCTAssertFalse(FileManager.default.fileExists(atPath: outer.path))
  }

  func testUnfinishedWorkInsideKeepsTheConfirmedOuterOne() throws {
    try write(".git/info/exclude", ".wt/\n")
    let outer = try addWorktree("out", branch: "out")
    let first = try addWorktree("out/.wt/first", branch: "first")
    let second = try addWorktree("out/.wt/second", branch: "second")
    let request = CleanDeleteRequest(
      path: outer.path, branch: nil, head: "", innerWorktrees: [first.path, second.path],
      deleteBranch: false)
    func check(_ names: String, line: UInt = #line) throws {
      XCTAssertEqual(
        try run([request])[outer.path], .failed(CleanFailure(step: .innerDirty, log: names)),
        line: line)
      XCTAssertEqual(
        try String(contentsOfFile: second.path + "/a.txt", encoding: .utf8), "edited", line: line)
    }
    try write("a.txt", "edited", in: second.path)
    try check(".wt/second")
    XCTAssertTrue(git(["worktree", "lock", first.path]).isSuccess)
    try check(".wt/first, .wt/second")
    XCTAssertTrue(git(["worktree", "unlock", first.path]).isSuccess)
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: first.path))
    try write("MERGE_HEAD", first.head, in: gitDir)
    try check(".wt/first, .wt/second")
    try FileManager.default.removeItem(atPath: gitDir + "/MERGE_HEAD")
    let pointer = first.path + "/.git"
    try FileManager.default.moveItem(atPath: pointer, toPath: dir.path + "/pointer")
    try check(".wt/first, .wt/second")
    try FileManager.default.moveItem(atPath: dir.path + "/pointer", toPath: pointer)
    try check(".wt/second")
    try write("a.txt", "one\n", in: second.path)
    XCTAssertEqual(try run([request])[outer.path], .succeeded(branch: nil, pruned: false))
  }

  func testAnInnerWorktreeThatIsNotDeletedKeepsTheOuterOne() throws {
    try write(".git/info/exclude", ".wt/\n")
    let outer = try addWorktree("out", branch: "out")
    let inner = try addWorktree("out/.wt/in", branch: "in")
    let requests = [inner, outer].map { $0.request(deleteBranch: false) }
    try write("a.txt", "edited", in: inner.path)
    var outcomes = try run(requests)
    XCTAssertEqual(outcomes[inner.path], .failed(CleanFailure(step: .dirty, log: "")))
    XCTAssertEqual(outcomes[outer.path], .failed(CleanFailure(step: .innerWorktrees(1), log: "")))
    XCTAssertTrue(FileManager.default.fileExists(atPath: inner.path + "/a.txt"))
    try write("a.txt", "one\n", in: inner.path)
    outcomes = try run(requests)
    XCTAssertEqual(outcomes[inner.path], .succeeded(branch: nil, pruned: false))
    XCTAssertEqual(outcomes[outer.path], .succeeded(branch: nil, pruned: false))
  }
}
