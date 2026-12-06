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
    var entries: [String: GitStatus.Entry] = [:]
    for path in staged { entries[path] = GitStatus.Entry(staged: .modified, unstaged: nil) }
    for path in changes {
      entries[path] = GitStatus.Entry(staged: entries[path]?.staged, unstaged: .modified)
    }
    return ScmChangedFilesRows(
      root: Self.root,
      changes: ScmChanges.build(
        GitStatus(entries: entries, untrackedDirectories: [], branch: nil, stagedVersions: [:])),
      allTitle: "all", titles: [.staged: "staged", .changes: "changes"])
  }

  private func key(_ path: String, _ kind: EditorDiff.Kind) -> EditorDiff.Key {
    EditorDiff.Key(root: Self.root, path: path, kind: kind)
  }

  func testOnlySectionsWithFilesHaveAParentRowAndEachRowIsItsListOrDiff() {
    let both = rows(staged: ["s.txt"], changes: ["a.txt", "b.txt"])
    XCTAssertEqual(both.count, 6)
    XCTAssertEqual(both.row(at: 0), .parent(title: "all", count: 3))
    XCTAssertEqual(both.id(at: 0), AnyHashable(DiffListID.allChanges))
    XCTAssertEqual(both.index(of: AnyHashable(DiffListID.allChanges)), 0)
    XCTAssertEqual(both.row(at: 1), .parent(title: "staged", count: 1))
    XCTAssertEqual(both.row(at: 3), .parent(title: "changes", count: 2))
    XCTAssertEqual(both.index(of: key("s.txt", .staged)), 2)
    XCTAssertEqual(both.index(of: key("b.txt", .workingTree)), 5, "すべての変更と 2 つの区分の親の後")
    XCTAssertEqual(both.id(at: 5), AnyHashable(key("b.txt", .workingTree)))
    XCTAssertEqual(both.id(at: 3), AnyHashable(DiffListID.section(.changes)), "親の行はその区分の一覧")
    XCTAssertEqual(both.index(of: AnyHashable(DiffListID.section(.changes))), 3)

    let shared = rows(staged: ["a.txt"], changes: ["a.txt"])
    XCTAssertEqual(shared.row(at: 0), .parent(title: "all", count: 1), "両方の区分に在るファイルは 1 件")

    let unstagedOnly = rows(staged: [], changes: ["a.txt", "b.txt"])
    XCTAssertEqual(unstagedOnly.count, 4, "空の区分は親の行ごと出さない")
    XCTAssertEqual(unstagedOnly.row(at: 0), .parent(title: "all", count: 2))
    XCTAssertEqual(unstagedOnly.row(at: 1), .parent(title: "changes", count: 2))
    XCTAssertEqual(unstagedOnly.index(of: key("b.txt", .workingTree)), 3)
    XCTAssertEqual(unstagedOnly.id(at: 3), AnyHashable(key("b.txt", .workingTree)))
    XCTAssertNil(unstagedOnly.index(of: AnyHashable(DiffListID.section(.staged))))

    let empty = rows(staged: [], changes: [])
    XCTAssertEqual(empty.count, 0, "件数 0 では「すべての変更」の親の行も出さない")
    XCTAssertNil(empty.index(of: AnyHashable(DiffListID.allChanges)))
  }
}
