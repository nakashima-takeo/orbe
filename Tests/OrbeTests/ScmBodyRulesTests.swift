import XCTest

@testable import Orbe

/// Changes の本体の決まり（既定の一覧・戻り先・区分を移ったファイルの追従・表示に合う行・一覧のファイルの列）。
///
/// 壊れると何が起きるか。「変更」の区分が空のとき、ステージ済みの一覧が出ない。左の列に行の無いファイルの個別から「一覧」で
/// 戻れない。ステージしたファイルの個別が「行の無いファイル」に化けて、左の列の選択が外れる。区分に残っているファイルまで
/// 追従で開き直す。一覧に別の区分のファイルや別の種類の差分が混ざる。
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

  func testTheDefaultListPrefersChangesThenStaged() {
    XCTAssertEqual(
      ScmBodyRules.defaultList(changes(staged: ["a"], changed: ["b"])), .section(.changes))
    XCTAssertEqual(ScmBodyRules.defaultList(changes(staged: ["a"])), .section(.staged))
    XCTAssertNil(ScmBodyRules.defaultList(changes()))
  }

  func testTheReturnListIsTheFilesSectionOrElseTheDefault() {
    let changes = changes(staged: ["a"], changed: ["b"])
    XCTAssertEqual(
      ScmBodyRules.returnList(of: key("a", .staged), in: changes), .section(.staged))
    XCTAssertEqual(
      ScmBodyRules.returnList(of: key("a", .workingTree), in: changes), .section(.changes),
      "行の無いファイルは既定の一覧へ戻る")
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
  }

  func testRowsMatchTheShownBody() {
    let changes = changes(staged: ["a"])
    XCTAssertEqual(
      ScmBodyRules.row(of: key("a", .staged), in: changes),
      ScmRowID(section: .staged, path: "a"))
    XCTAssertNil(ScmBodyRules.row(of: key("a", .workingTree), in: changes))
    XCTAssertEqual(
      ScmBodyRules.row(of: .section(.changes)), ScmRowID(section: .changes, path: nil))
  }

  func testAListsFilesAreItsSectionsFilesAsThatSectionsKind() {
    let changes = changes(staged: ["b", "a"], changed: ["c"])
    XCTAssertEqual(
      ScmBodyRules.files(of: .section(.staged), root: root, in: changes),
      [key("a", .staged), key("b", .staged)])
    XCTAssertEqual(
      ScmBodyRules.files(of: .section(.changes), root: root, in: changes),
      [key("c", .workingTree)])
  }
}
