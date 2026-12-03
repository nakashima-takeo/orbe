import XCTest

@testable import Orbe

/// 検索欄に打った文字の分類（`WorktreeQueryClassifier`）。壊れると、↵ が打った人の意図（番号で探す・既存の
/// ブランチを開く・新しいブランチを作る・自然文で始める）と別の行き先へ進むか、git の答えが届いた瞬間に行の種類が
/// 入れ替わる。
final class WorktreeQueryClassifierTests: OrbeTestCase {
  private let rules = WorktreeNewBranchRules(
    localBranches: ["main", "fix/login", "ログイン修正"], remoteBranches: ["origin/feat/remote"],
    remoteBranchesLanded: true, worktreePaths: [], template: "/wt/{slug}", repoPath: "/repo")

  /// 字面と git の答えから、番号検索・既存一致・新規ブランチ名・自然文に分かれる。既存のブランチ名は、日本語でも
  /// 自然文より先に既存一致になる。種別が git の答えで決まる入力は、git に問う名前になる（問わないと、答えを待つ
  /// ↵ が永久に保留される）。
  func testQueryIsClassifiedByItsTextAndGitsAnswer() {
    assertKind("", .empty)
    assertKind(" #221 ", .number("221"))
    assertKind("#", .number(""))
    assertKind("ログイン画面が白くなる", .naturalLanguage("ログイン画面が白くなる"))
    assertKind("fix the login", .naturalLanguage("fix the login"))
    assertKind("-x", .naturalLanguage("-x"))
    assertKind("ログイン修正", .existing("ログイン修正"))
    assertKind("feat/remote", .existing("feat/remote"))
    assertKind("feat/new", gitSaysValid: true, .newBranch("feat/new"))
    assertKind("bad..name", gitSaysValid: false, .naturalLanguage("bad..name"))
    assertKind("fix", gitSaysValid: true, .naturalLanguage("fix"))
  }

  /// 決めるための材料（一覧・今の入力への git の答え・リモートの列挙）が揃うまでは未決定で、その間に自然文や
  /// 新規ブランチ名と読まない。
  func testUndecidedUntilTheFactsForTheCurrentInputArrive() {
    XCTAssertEqual(
      WorktreeQueryClassifier.classify("feat/new", rules: nil, gitAnswer: ("feat/new", true)),
      .undecided(.rules), "一覧の着地前")
    XCTAssertEqual(
      WorktreeQueryClassifier.classify("#12", rules: nil, gitAnswer: nil), .number("12"),
      "番号検索は一覧を待たない")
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

  /// git の答えを渡すときは、その入力が git に問う名前になることも確かめる。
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
