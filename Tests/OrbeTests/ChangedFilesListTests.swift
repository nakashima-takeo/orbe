import XCTest

@testable import Orbe

/// Changes の変更ファイルの一覧の行の組——区分の親の行は、ファイルのある区分にだけ出て、その区分の一覧を表す。ファイルの行の
/// 番号と diff の識別は、出ている親の行を数えて対応づける。
///
/// 壊れると何が起きるか。ステージした変更が無いときに、空の「ステージ済み」の親の行が出る。一覧を開いたとき、本体に出ている
/// 「変更」の区分の diff や一覧と違う行が選ばれ、そのまま ↵ を押すと、本体と別のものが開く。
final class ChangedFilesListTests: OrbeTestCase {
  private static let root = "/r"

  private func rows(staged: [String], changes: [String]) -> ScmChangedFilesRows {
    let file = { (path: String) in
      ScmChanges.File(
        row: GitStatus.Row(path: path, originalPath: nil), badge: .modified, opensAsFile: true,
        discardMovesToTrash: false)
    }
    return ScmChangedFilesRows(
      root: Self.root,
      changes: ScmChanges(
        staged: staged.map(file), changes: changes.map(file), head: nil, stagedVersions: [:]),
      titles: [.staged: "staged", .changes: "changes"])
  }

  private func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: Self.root, path: path, kind: kind)
  }

  func testOnlySectionsWithFilesHaveAParentRowAndEachRowIsItsListOrDiff() {
    let both = rows(staged: ["s.txt"], changes: ["a.txt", "b.txt"])
    XCTAssertEqual(both.count, 5)
    XCTAssertEqual(both.row(at: 0), .parent(title: "staged", count: 1))
    XCTAssertEqual(both.row(at: 2), .parent(title: "changes", count: 2))
    XCTAssertEqual(both.index(of: key("s.txt", .staged)), 1)
    XCTAssertEqual(both.index(of: key("b.txt", .workingTree)), 4, "2 つの親の行の後")
    XCTAssertEqual(both.id(at: 4), AnyHashable(key("b.txt", .workingTree)))
    XCTAssertEqual(both.id(at: 2), AnyHashable(DiffListID.section(.changes)), "親の行はその区分の一覧")
    XCTAssertEqual(both.index(of: AnyHashable(DiffListID.section(.changes))), 2)

    let unstagedOnly = rows(staged: [], changes: ["a.txt", "b.txt"])
    XCTAssertEqual(unstagedOnly.count, 3, "空の区分は親の行ごと出さない")
    XCTAssertEqual(unstagedOnly.row(at: 0), .parent(title: "changes", count: 2))
    XCTAssertEqual(unstagedOnly.index(of: key("b.txt", .workingTree)), 2)
    XCTAssertEqual(unstagedOnly.id(at: 2), AnyHashable(key("b.txt", .workingTree)))
    XCTAssertNil(unstagedOnly.index(of: AnyHashable(DiffListID.section(.staged))))
  }
}
