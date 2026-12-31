import XCTest

@testable import Orbe

final class WorktreeQueryClassifierTests: OrbeTestCase {
  private let rules = WorktreeNewBranchRules(
    localBranches: ["main", "fix/login", "ログイン修正"],
    remoteBranches: [GitRemoteBranchRef(remote: "origin", branch: "feat/remote")],
    remoteBranchesLanded: true, worktrees: [], template: "/wt/{slug}", repoPath: "/repo")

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
      localBranches: ["main"], remoteBranches: [], remoteBranchesLanded: false, worktrees: [],
      template: "/wt/{slug}", repoPath: "/repo")
    XCTAssertEqual(
      WorktreeQueryClassifier.classify(
        "feat/new", rules: beforeFetch, gitAnswer: ("feat/new", true)),
      .undecided(.remoteFetch), "リモートに同じ名前が現れうる間")
  }

  func testWorktreeNewBranchRulesRejectsCombiningSlashHierarchyCollisions() {
    let branchRules = WorktreeNewBranchRules(
      localBranches: ["feat", "topic/\u{0301}child"], remoteBranches: [],
      remoteBranchesLanded: true,
      worktrees: [GitWorktree(path: "/wt/dup-\u{0301}x", branch: nil, head: "1", isMain: false)],
      template: "/wt/{slug}", repoPath: "/repo")

    XCTAssertFalse(branchRules.allows("feat/\u{0301}sub"), "既存親ブランチ配下の結合文字付き子ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("feat/\u{0308}sub"), "既存親ブランチ配下の U+0308 付き子ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("topic"), "結合文字付き子ブランチが存在する親ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("dup/\u{0301}x"), "結合文字付きスラッシュのスラッグ衝突を拒否する")
    XCTAssertTrue(branchRules.allows("feature/\u{0301}ok"), "衝突しない新規ブランチは許可する")
  }

  func testWorktreeNewBranchRulesTreatsNFCAndNFDAsCanonicallyEquivalent() {
    let branchRules = WorktreeNewBranchRules(
      localBranches: ["バグ", "ハ\u{3099}ク\u{3099}2/child", "か\u{3099}"], remoteBranches: [],
      remoteBranchesLanded: true, worktrees: [],
      template: "/wt/{slug}", repoPath: "/repo")

    XCTAssertFalse(branchRules.allows("ハ\u{3099}ク\u{3099}/sub"), "NFC 親に対する NFD 子ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("バグ2"), "NFD 子に対する NFC 親ブランチを拒否する")
    XCTAssertFalse(branchRules.allows("が/\u{0301}sub"), "NFD 親に対する NFC かつ結合文字付き `/` の子ブランチを拒否する")
    XCTAssertTrue(branchRules.allows("ハ\u{3099}ク\u{3099}別/sub"), "衝突しない別ブランチは許可する")
  }

  func testWorktreeNewBranchRulesRejectsCombiningSlashRemoteBranches() throws {
    let remotes = ["origin", "origin\u{0600}"]
    let remoteBranches = try [
      "origin/\u{0301}feat", "origin/\u{0301}feat/sub", "origin\u{0600}/other",
    ].map { try XCTUnwrap(GitRemoteBranchRef.matching($0, in: remotes)) }
    let branchRules = WorktreeNewBranchRules(
      localBranches: ["main"], remoteBranches: remoteBranches,
      remoteBranchesLanded: true, worktrees: [],
      template: "/wt/{slug}", repoPath: "/repo")

    XCTAssertFalse(branchRules.allows("\u{0301}feat"), "Extend 結合文字付き `/` のリモートブランチ衝突を検知する")
    XCTAssertFalse(branchRules.allows("\u{0301}feat/sub"), "階層付きリモートブランチの同名衝突を検知する")
    XCTAssertTrue(branchRules.allows("sub"), "結合文字付きリモートブランチの誤分割で無関係な ASCII ブランチを拒否しない")
    XCTAssertFalse(branchRules.allows("other"), "Prepend 結合文字付き `/` のリモートブランチ衝突を検知する")
  }

  func testWorktreeNewBranchRulesUsesStructuredBranchNameForSlashedRemotesAndHEADSuffix() {
    let branchRules = WorktreeNewBranchRules(
      localBranches: ["main"],
      remoteBranches: [
        GitRemoteBranchRef(remote: "team/upstream", branch: "feat"),
        GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD"),
      ],
      remoteBranchesLanded: true, worktrees: [],
      template: "/wt/{slug}", repoPath: "/repo")

    XCTAssertFalse(branchRules.allows("feat"))
    XCTAssertFalse(branchRules.allows("team/upstream/feat"))
    XCTAssertFalse(branchRules.allows("release/HEAD"))
    XCTAssertFalse(branchRules.allows("team/upstream/release/HEAD"))
    XCTAssertTrue(branchRules.allows("upstream/feat"), "最初の `/` で誤分割した名前を拒否しない")
    XCTAssertTrue(branchRules.allows("upstream/release/HEAD"))
    XCTAssertEqual(
      WorktreeQueryClassifier.classify("feat", rules: branchRules, gitAnswer: nil),
      .existing("feat"))
    XCTAssertEqual(
      WorktreeQueryClassifier.classify("release/HEAD", rules: branchRules, gitAnswer: nil),
      .existing("release/HEAD"))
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
