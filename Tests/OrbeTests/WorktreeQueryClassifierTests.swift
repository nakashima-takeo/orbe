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

  func testWorktreeNewBranchRulesRejectsCombiningSlashHierarchyCollisions() {
    let branchRules = WorktreeNewBranchRules(
      localBranches: ["feat", "topic/\u{0301}child"], remoteBranches: [],
      remoteBranchesLanded: true, worktreePaths: ["/wt/dup-\u{0301}x"],
      template: "/wt/{slug}", repoPath: "/repo")

    XCTAssertFalse(branchRules.allows("feat/\u{0301}sub"), "既存親ブランチ配下の結合文字付き子ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("feat/\u{0308}sub"), "既存親ブランチ配下の U+0308 付き子ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("topic"), "結合文字付き子ブランチが存在する親ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("dup/\u{0301}x"), "結合文字付きスラッシュのスラッグ衝突を拒否する")
    XCTAssertTrue(branchRules.allows("feature/\u{0301}ok"), "衝突しない新規ブランチは許可する")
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
