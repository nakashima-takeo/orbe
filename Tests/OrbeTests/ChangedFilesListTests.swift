import OrbeTestSupport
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

  /// コミットの変更ファイル一覧は親の行・見出し・各ファイル行を順に並べ、0 件では空（count == 0）になる。
  func testCommitChangedFilesRowsListsParentHeadingAndFilesAndHidesWhenEmpty() {
    let oid = String(repeating: "a", count: 40)
    let parent = String(repeating: "b", count: 40)
    let files = [
      GitCommitDetail.File(
        path: "dir/added.txt", originalPath: nil, status: .added,
        counts: GitLineCounts(added: 3, deleted: 0), isBinary: false),
      GitCommitDetail.File(
        path: "moved.txt", originalPath: "old.txt", status: .renamed,
        counts: GitLineCounts(added: 1, deleted: 1), isBinary: false),
    ]
    let rows = CommitChangedFilesRows(
      root: Self.root, oid: oid, parent: parent, origin: .changes, files: files,
      parentTitle: "コミット aaaaaaa（すべて一覧）", headingTitle: "変更ファイル")

    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(rows.row(at: 0), .parent(title: "コミット aaaaaaa（すべて一覧）", count: 2))
    XCTAssertEqual(rows.id(at: 0), AnyHashable(DiffListID.commit(oid: oid, origin: .changes)))
    XCTAssertEqual(rows.index(of: AnyHashable(DiffListID.commit(oid: oid, origin: .changes))), 0)
    XCTAssertEqual(rows.row(at: 1), .heading(title: "変更ファイル", count: 2, key: nil))
    XCTAssertNil(rows.id(at: 1))
    XCTAssertEqual(rows.row(at: 2), .file(.changed("dir/added.txt", badge: .added)))
    XCTAssertEqual(rows.row(at: 3), .file(.changed("moved.txt", badge: .modified)))

    let movedKey = EditorDiff.Key(
      root: Self.root, path: "moved.txt",
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: oid, parent: parent, originalPath: "old.txt", origin: .changes)))
    XCTAssertEqual(rows.id(at: 3), AnyHashable(movedKey))
    XCTAssertEqual(rows.index(of: AnyHashable(movedKey)), 3)

    let otherOid = String(repeating: "c", count: 40)
    XCTAssertNil(rows.index(of: AnyHashable(DiffListID.commit(oid: otherOid, origin: .changes))))

    let empty = CommitChangedFilesRows(
      root: Self.root, oid: oid, parent: parent, origin: .changes, files: [],
      parentTitle: "コミット aaaaaaa（すべて一覧）", headingTitle: "変更ファイル")
    XCTAssertEqual(empty.count, 0)
    XCTAssertNil(empty.index(of: AnyHashable(DiffListID.commit(oid: oid, origin: .changes))))
  }

  /// 先頭親行（PR コミットの「PR の概要へ戻る」）は有ファイル時に先頭へ差し込まれ、0 件時は先頭親行 1 行だけを出す。
  @MainActor
  func testCommitChangedFilesRowsSupportsLeadingParentForFilesAndEmptyCommit() throws {
    let oid = String(repeating: "a", count: 40)
    let parent = String(repeating: "b", count: 40)
    let prKey = PullRequestState.Key(
      commonDir: TestScratch.caseDir.appendingPathComponent("pr-rows-\(UUID().uuidString)").path,
      id: try XCTUnwrap(GitHubItemID(repo: "o/r", number: 5)))
    let prState = PullRequestState.shared(for: prKey, source: PullRequestFakeGitHub().source)
    let overviewId = AnyHashable(DiffListID.pullRequestOverview(prState))
    let leading = CommitChangedFilesRows.LeadingParent(
      id: overviewId, title: "PR の概要へ戻る", icon: .overview)
    let file = GitCommitDetail.File(
      path: "src/a.swift", originalPath: nil, status: .modified,
      counts: GitLineCounts(added: 2, deleted: 1), isBinary: false)

    let withFiles = CommitChangedFilesRows(
      root: Self.root, oid: oid, parent: parent, origin: .pullRequest(prState), files: [file],
      parentTitle: "コミット aaaaaaa（すべて一覧）", headingTitle: "変更ファイル",
      leadingParent: leading)
    XCTAssertEqual(withFiles.count, 4)
    XCTAssertEqual(withFiles.row(at: 0), .parent(title: "PR の概要へ戻る", count: nil, icon: .overview))
    XCTAssertEqual(withFiles.id(at: 0), overviewId)
    XCTAssertEqual(withFiles.index(of: overviewId), 0)
    XCTAssertEqual(withFiles.row(at: 1), .parent(title: "コミット aaaaaaa（すべて一覧）", count: 1))
    XCTAssertEqual(
      withFiles.id(at: 1), AnyHashable(DiffListID.commit(oid: oid, origin: .pullRequest(prState))))
    XCTAssertEqual(
      withFiles.index(of: AnyHashable(DiffListID.commit(oid: oid, origin: .pullRequest(prState)))),
      1)
    XCTAssertEqual(withFiles.row(at: 2), .heading(title: "変更ファイル", count: 1, key: nil))
    XCTAssertNil(withFiles.id(at: 2))
    let fileKey = EditorDiff.Key(
      root: Self.root, path: "src/a.swift",
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: oid, parent: parent, originalPath: nil, origin: .pullRequest(prState))))
    XCTAssertEqual(withFiles.id(at: 3), AnyHashable(fileKey))
    XCTAssertEqual(withFiles.index(of: AnyHashable(fileKey)), 3)

    let empty = CommitChangedFilesRows(
      root: Self.root, oid: oid, parent: parent, origin: .pullRequest(prState), files: [],
      parentTitle: "コミット aaaaaaa（すべて一覧）", headingTitle: "変更ファイル",
      leadingParent: leading)
    XCTAssertEqual(empty.count, 1)
    XCTAssertEqual(empty.row(at: 0), .parent(title: "PR の概要へ戻る", count: nil, icon: .overview))
    XCTAssertEqual(empty.id(at: 0), overviewId)
    XCTAssertEqual(empty.index(of: overviewId), 0)
    XCTAssertNil(
      empty.index(of: AnyHashable(DiffListID.commit(oid: oid, origin: .pullRequest(prState)))))
  }
}
