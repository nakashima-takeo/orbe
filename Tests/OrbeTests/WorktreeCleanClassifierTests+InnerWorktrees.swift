import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {
  func testAWorktreeInsideAnotherKeepsTheOuterOneOutOfSafe() throws {
    let root = TestScratch.caseDir.path
    let (outer, inner, deep) = (root + "/out", root + "/out/.wt/in", root + "/out/.wt/in/deep")
    let sibling = root + "/out-2"
    for path in [deep, sibling] { try makeFolder(path) }
    let rows = rows([
      GitWorktree(path: root, branch: "main", head: "", isMain: true),
      worktree(outer), worktree(inner), worktree(deep), worktree(sibling),
    ])
    XCTAssertEqual(rows[outer]?.group, .caution)
    XCTAssertEqual(rows[outer]?.innerWorktrees, [inner, deep])
    XCTAssertEqual(rows[outer]?.chips, [.innerWorktrees(2), .mergedInto("main")])
    XCTAssertEqual(rows[outer]?.lossNotes, [.innerWorktrees(2)])
    XCTAssertEqual(rows[inner]?.innerWorktrees, [deep])
    XCTAssertEqual(rows[inner]?.group, .caution)
    for path in [deep, sibling] {
      XCTAssertEqual(rows[path]?.group, .safe, path)
      XCTAssertEqual(rows[path]?.innerWorktrees, [], path)
    }
    XCTAssertEqual(rows[root]?.chips, [.mainWorktree])
  }

  func testWorktreesInsideAreCountedByTheirFoldersOnDisk() throws {
    let outer = TestScratch.caseDir.path + "/out"
    let (left, gone, locked) = (outer + "/left", outer + "/gone", outer + "/locked")
    try makeFolder(left)
    let outerRow = rows([
      worktree(outer), worktree(left, isPrunable: true), worktree(gone, isPrunable: true),
      worktree(locked, lockReason: "USB"),
    ])[outer]
    XCTAssertEqual(outerRow?.group, .caution)
    XCTAssertEqual(outerRow?.innerWorktrees, [left])
  }

  func testAMissingWorktreeHoldsNoOthers() {
    let rows = rows([
      worktree("/a/gone", isPrunable: true), worktree("/a/gone/locked", lockReason: "USB"),
    ])
    XCTAssertEqual(rows["/a/gone"]?.group, .safe)
    XCTAssertEqual(rows["/a/gone"]?.innerWorktrees, [])
  }

  func testNestedWorktreeUnderCombiningSlashDirectoryKeepsOuterOutOfSafe() throws {
    let root = TestScratch.caseDir.path
    let outer = root + "/orbe"
    let innerExtend = outer + "/\u{0301}wt/feat-x"
    let outerPrepend = root + "/orbe\u{0600}"
    let innerPrepend = outerPrepend + "/wt/feat-x"
    for path in [innerExtend, innerPrepend] { try makeFolder(path) }

    let rows = rows([
      GitWorktree(path: root, branch: "main", head: "", isMain: true),
      worktree(outer), worktree(innerExtend),
      worktree(outerPrepend), worktree(innerPrepend),
    ])
    XCTAssertEqual(rows[outer]?.group, .caution)
    XCTAssertEqual(rows[outer]?.innerWorktrees, [innerExtend])
    XCTAssertEqual(rows[outerPrepend]?.group, .caution)
    XCTAssertEqual(rows[outerPrepend]?.innerWorktrees, [innerPrepend])
    XCTAssertEqual(rows[innerExtend]?.group, .safe)
    XCTAssertEqual(rows[innerPrepend]?.group, .safe)
  }

  private func makeFolder(_ path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
  }

  private func worktree(_ path: String, isPrunable: Bool = false, lockReason: String? = nil)
    -> GitWorktree
  {
    GitWorktree(
      path: path, branch: path, head: "", isMain: false, isPrunable: isPrunable,
      lockReason: lockReason)
  }

  private func rows(_ worktrees: [GitWorktree]) -> [String: CleanRow] {
    let gone = GitUpstream(
      short: "origin/x", ref: "refs/remotes/origin/x", remote: "origin", remoteRef: "refs/heads/x",
      track: .gone)
    let probe = WorktreeCleanProbe(
      status: clean, containment: .patchEquivalent(target: "main"), operation: .none,
      submoduleCommits: 0, unreferencedCommits: 0)
    let paths = worktrees.map(\.path)
    let rows = WorktreeCleanClassifier.rows(
      .init(
        worktrees: worktrees,
        localBranches: paths.map { GitBranch(name: $0, relativeDate: "", upstream: gone) },
        branchPRStates: Dictionary(uniqueKeysWithValues: paths.map { ($0, .loaded([])) }),
        probes: Dictionary(uniqueKeysWithValues: paths.map { ($0, probe) })))
    return Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
  }
}
