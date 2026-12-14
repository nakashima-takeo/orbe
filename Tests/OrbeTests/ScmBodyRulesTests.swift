import XCTest

@testable import Orbe

/// Changes の本体の決まり（戻り先・区分を移ったファイルの追従・一覧のファイルの列）。既定の一覧（本体が空のときに出す一覧）と、
/// 本体の表示に合う左の列の行は、pane のテスト（`SourceControlPaneTests+ChangesDiff`）が、本体に出た一覧と左の列の選択を
/// 見て守る。
///
/// 壊れると何が起きるか。左の列に行の無いファイルの個別から、「一覧」で戻れない。ステージしたファイルの個別が行の無い
/// ファイルとして扱われ、左の列の選択が外れる。区分に残っているファイルまで追従で開き直す。一覧に別の区分のファイルや別の
/// 種類の差分が混ざる。
final class ScmBodyRulesTests: OrbeTestCase {
  private let root = "/repo"

  private func changes(staged: [String] = [], changed: [String] = []) -> ScmChanges {
    var entries: [String: GitStatus.Entry] = [:]
    for path in Set(staged + changed) {
      entries[path] = GitStatus.Entry(
        staged: staged.contains(path) ? .modified : nil,
        unstaged: changed.contains(path) ? .modified : nil)
    }
    return ScmChanges.build(
      GitStatus(
        entries: entries, untrackedDirectories: [],
        branch: GitStatus.Branch(name: "main", commit: "abc", upstream: nil), stagedVersions: [:]))
  }

  private func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: root, path: path, kind: kind)
  }

  func testDefaultListAndCanShowDependOnTotalCount() {
    XCTAssertNil(ScmBodyRules.defaultList(.empty))
    let stagedOnly = changes(staged: ["a"])
    XCTAssertEqual(ScmBodyRules.defaultList(stagedOnly), .allChanges)
    XCTAssertEqual(ScmBodyRules.defaultList(changes(changed: ["b"])), .allChanges)
    XCTAssertFalse(ScmBodyRules.canShow(.allChanges, in: .empty))
    XCTAssertFalse(ScmBodyRules.canShow(.section(.staged), in: .empty), "総件数 0 では区分の一覧も出せない")
    XCTAssertFalse(ScmBodyRules.canShow(.section(.changes), in: .empty))
    XCTAssertTrue(ScmBodyRules.canShow(.allChanges, in: stagedOnly))
    XCTAssertTrue(ScmBodyRules.canShow(.section(.staged), in: stagedOnly))
    XCTAssertTrue(
      ScmBodyRules.canShow(.section(.changes), in: stagedOnly), "総件数 1 以上なら片方の区分が空でも出せる")
  }

  func testTheReturnListIsTheFilesSectionOrElseTheDefault() {
    let changes = changes(staged: ["a"], changed: ["b"])
    XCTAssertEqual(
      ScmBodyRules.returnList(of: key("a", .staged), in: changes), .section(.staged))
    XCTAssertEqual(
      ScmBodyRules.returnList(of: key("a", .workingTree), in: changes), .allChanges,
      "行の無いファイルは既定の一覧（「すべての変更」）へ戻る")
    XCTAssertNil(ScmBodyRules.returnList(of: key("a", .workingTree), in: .empty))
  }

  func testSingleKeyPrefersWorkingTreeForAllChangesAndKeepsSectionKinds() {
    let changes = changes(staged: ["both", "staged"], changed: ["both", "unstaged"])
    XCTAssertEqual(
      ScmBodyRules.singleKey(of: key("both", .allChanges), in: changes), key("both", .workingTree))
    XCTAssertEqual(
      ScmBodyRules.singleKey(of: key("unstaged", .allChanges), in: changes),
      key("unstaged", .workingTree))
    XCTAssertEqual(
      ScmBodyRules.singleKey(of: key("staged", .allChanges), in: changes), key("staged", .staged))
    XCTAssertEqual(
      ScmBodyRules.singleKey(of: key("both", .staged), in: changes), key("both", .staged),
      "区分の一覧の区画はそのまま")
  }

  func testFollowingMovesToTheOtherSectionOnlyWhenTheFileLeftItsOwn() {
    let before = changes(changed: ["a", "b"])
    let staged = changes(staged: ["a"], changed: ["b"])
    XCTAssertEqual(
      ScmBodyRules.follow(key("a", .workingTree), from: before, to: staged), key("a", .staged))
    XCTAssertNil(
      ScmBodyRules.follow(key("b", .workingTree), from: before, to: staged), "区分に残っている")
    XCTAssertNil(
      ScmBodyRules.follow(key("a", .workingTree), from: before, to: changes(changed: ["b"])),
      "どちらの区分にも無い")
    XCTAssertNil(
      ScmBodyRules.follow(key("a", .workingTree), from: changes(staged: ["a"]), to: staged),
      "前の区分の中身でも「変更」の区分に無かった")
    // 逆向き（ステージ解除）と両区分（MM）からのステージ追従
    XCTAssertEqual(
      ScmBodyRules.follow(key("a", .staged), from: staged, to: before), key("a", .workingTree),
      "ステージ解除で「変更」へ移れば作業ツリー diff へ追従")
    let both = changes(staged: ["a"], changed: ["a", "b"])
    XCTAssertEqual(
      ScmBodyRules.follow(key("a", .workingTree), from: both, to: staged), key("a", .staged),
      "両区分にあったファイルをステージしきって「変更」から抜ければステージ済みへ追従")
  }

  func testAListsFilesAreItsSectionsFilesAsThatSectionsKind() {
    let changes = changes(staged: ["b", "a"], changed: ["b", "c"])
    XCTAssertEqual(
      ScmBodyRules.files(of: .allChanges, root: root, in: changes),
      [key("a", .allChanges), key("b", .allChanges), key("c", .allChanges)])
    XCTAssertEqual(
      ScmBodyRules.files(of: .section(.staged), root: root, in: changes),
      [key("a", .staged), key("b", .staged)])
    XCTAssertEqual(
      ScmBodyRules.files(of: .section(.changes), root: root, in: changes),
      [key("b", .workingTree), key("c", .workingTree)])
  }
}
