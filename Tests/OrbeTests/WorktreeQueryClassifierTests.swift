import XCTest

@testable import Orbe

final class WorktreeQueryClassifierTests: OrbeTestCase {
  private let rules = WorktreeNewBranchRules(
    localBranches: ["main", "fix/login", "ログイン修正"], remoteBranches: ["origin/feat/remote"],
    remoteBranchesLanded: true, worktreePaths: [], template: "/wt/{slug}", repoPath: "/repo")

  func testQueryIsClassifiedByItsTextAndGitsAnswer() {
    assertKind("", .empty)
    assertKind(" #221 ", .number("221"))
    assertKind("#", .number(""))
    assertKind("ログイン画面が白くなる", .uncreatable)
    assertKind("fix the login", .uncreatable)
    assertKind("-x", .uncreatable)
    assertKind("ログイン修正", .existing("ログイン修正"))
    assertKind("feat/remote", .existing("feat/remote"))
    assertKind("origin/feat/remote", .existing("origin/feat/remote"))
    assertKind("feat/new", gitSaysValid: true, .newBranch("feat/new"))
    assertKind("bad..name", gitSaysValid: false, .uncreatable)
    assertKind("fix", gitSaysValid: true, .uncreatable)
  }

  func testUndecidedUntilTheFactsForTheCurrentInputArrive() {
    XCTAssertEqual(
      WorktreeQueryClassifier.classify("feat/new", rules: rules, gitAnswer: ("feat/ne", true)),
      .undecided(.gitAnswer), "前の入力への答えは使わない")

    let beforeFetch = WorktreeNewBranchRules(
      localBranches: ["main"], remoteBranches: [], remoteBranchesLanded: false, worktreePaths: [],
      template: "/wt/{slug}", repoPath: "/repo")
    XCTAssertEqual(
      WorktreeQueryClassifier.classify(
        "feat/new", rules: beforeFetch, gitAnswer: ("feat/new", true)),
      .undecided(.remoteFetch), "リモートに同じ名前が現れうる間")
  }

  private func assertKind(
    _ query: String, gitSaysValid: Bool? = nil, _ expected: WorktreeQueryKind,
    line: UInt = #line
  ) {
    let name = query.trimmingCharacters(in: .whitespaces)
    if gitSaysValid != nil {
      XCTAssertEqual(WorktreeQueryClassifier.gitCheckName(query), name, query, line: line)
    }
    XCTAssertEqual(
      WorktreeQueryClassifier.classify(
        query, rules: rules, gitAnswer: gitSaysValid.map { (name, $0) }), expected, query,
      line: line)
  }
}
