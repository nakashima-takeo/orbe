import XCTest

@testable import Orbe

extension WorktreeCleanClassifierTests {
  func testAWorktreeInsideAnotherKeepsTheOuterOneOutOfSafe() {
    let rows = rows([
      GitWorktree(path: "/a", branch: "main", head: "", isMain: true),
      worktree("/a/out"), worktree("/a/out/.wt/in"), worktree("/a/out/.wt/in/deep"),
      worktree("/a/out/.wt/gone", isPrunable: true), worktree("/a/out-2"),
    ])
    let outer = rows["/a/out"]
    XCTAssertEqual(outer?.group, .caution)
    XCTAssertEqual(outer?.innerWorktrees, ["/a/out/.wt/in", "/a/out/.wt/in/deep"])
    XCTAssertEqual(outer?.chips, [.innerWorktrees(2), .mergedInto("main")])
    XCTAssertEqual(outer?.lossNotes, [.innerWorktrees(2)])
    XCTAssertEqual(rows["/a/out/.wt/in"]?.innerWorktrees, ["/a/out/.wt/in/deep"])
    XCTAssertEqual(rows["/a/out/.wt/in"]?.group, .caution)
    for path in ["/a/out/.wt/in/deep", "/a/out/.wt/gone", "/a/out-2"] {
      XCTAssertEqual(rows[path]?.group, .safe, path)
      XCTAssertEqual(rows[path]?.innerWorktrees, [], path)
    }
    XCTAssertEqual(rows["/a"]?.chips, [.mainWorktree])
  }

  func testAMissingWorktreeHoldsNoOthers() {
    let rows = rows([
      worktree("/a/gone", isPrunable: true), worktree("/a/gone/locked", lockReason: "USB"),
    ])
    XCTAssertEqual(rows["/a/gone"]?.group, .safe)
    XCTAssertEqual(rows["/a/gone"]?.innerWorktrees, [])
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
