import XCTest

@testable import Orbe

/// 検索欄に打った文字の分類（`WorktreeQueryClassifier`）。壊れると、↵ が打った人の意図（番号で探す・既存の
/// ブランチを開く・新しいブランチを作る・タイトルで Issue・PR を探す）と別の行き先へ進むか、git の答えが届いた瞬間に
/// 行の種類が入れ替わる。
final class WorktreeQueryClassifierTests: OrbeTestCase {
  private let rules = WorktreeNewBranchRules(
    localBranches: ["main", "fix/login", "ログイン修正"], remoteBranches: ["origin/feat/remote"],
    remoteBranchesLanded: true, worktreePaths: [], template: "/wt/{slug}", repoPath: "/repo")

  /// 字面と git の答えから、番号検索・既存一致・新規ブランチ名・作れない名前に分かれる。ASCII 以外の文字を含む入力は
  /// 字面だけで作れない名前になる（Issue・PR を探すための入力）が、既存のブランチ名なら日本語でも既存一致になる。種別が
  /// git の答えで決まる入力は、git に問う名前になる（問わないと、答えを待つ ↵ が永久に保留される）。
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

  /// 決めるための材料（今の入力への git の答え・リモートの列挙）が揃うまでは未決定で、その間に作れない名前や
  /// 新規ブランチ名と読まない。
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
