import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミット差分のファイル見出し（`.review` スタイル・`<shortSha> 一覧` 戻りボタン・削除ファイルの「開く」無効化）。
extension DiffHeaderPictureTests {
  func testCommitHeaderDrawsCommitBackButtonAndReviewTrailing() throws {
    let commit = EditorDiff.CommitDiff(
      oid: "a1b2c3d4e5f6", parent: "0000000", originalPath: nil, origin: .changes)
    let commitKey = EditorDiff.Key(root: "/r", path: "Sources/app.swift", kind: .commit(commit))
    let modifiedFile = GitCommitDetail.File(
      path: "Sources/app.swift", originalPath: nil, status: .modified,
      counts: GitLineCounts(added: 5, deleted: 2), isBinary: false)
    let header = DiffFileHeader(commitKey, facts: .commit(modifiedFile), mark: .unsaved)
    XCTAssertEqual(header.badge, .modified)
    XCTAssertEqual(header.mark, .none, "コミット差分に未保存の丸は出さない")
    XCTAssertTrue(header.canOpenFile)
    XCTAssertNil(header.viewed)

    let width: CGFloat = 900
    let single = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: modifiedFile.counts,
        navigation: .back(.commit(commit.shortSha)), unresolvedCount: 0, stageState: nil,
        style: .review, collapsed: nil, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let elements = single.layers.flatMap(\.layer.elements)
    let buttons = headerButtons(in: single)
    let backRect = try XCTUnwrap(buttons[.back])
    XCTAssertEqual(
      backRect.minX, Theme.Layout.editorDiffHeaderLeadingPullRequest, accuracy: 0.5,
      "コミット見出しの左余白は .review スタイル")
    let backImages = elements.filter { element in
      guard case .image(let image) = element else { return false }
      return backRect.intersects(image.frame)
    }
    XCTAssertTrue(backImages.isEmpty, "コミット個別の戻りボタンにアイコンは置かない")
    let backLine = try XCTUnwrap(
      elements.compactMap { element -> ZoneTextLine? in
        guard case .text(let line) = element else { return nil }
        return line.runs.map(\.string).joined() == "a1b2c3d 一覧" ? line : nil
      }.first)
    XCTAssertEqual(backLine.runs.count, 2)
    XCTAssertEqual(backLine.runs[0].string, "a1b2c3d")
    XCTAssertEqual(backLine.runs[0].font, Theme.Typography.editorDiffHeaderBackSha)
    XCTAssertEqual(backLine.runs[1].string, " 一覧")
    XCTAssertEqual(backLine.runs[1].font, Theme.Typography.editorTextButton)

    let open = try XCTUnwrap(buttons[.openFile])
    XCTAssertEqual(open.maxX, width - Theme.Layout.editorDiffHeaderTrailing, accuracy: 0.5)
    XCTAssertNil(buttons[.stageFile])
    XCTAssertNil(buttons[.unstageFile])
    XCTAssertNil(buttons[.discardFile])
    XCTAssertNil(buttons[.viewed])
    XCTAssertEqual(trailingDividers(in: single, minX: width / 2), 0, "右側に区切り線を引かない")
  }

  func testCommitHeaderDisablesOpenFileForDeletedFile() {
    let commit = EditorDiff.CommitDiff(
      oid: "a1b2c3d4e5f6", parent: "0000000", originalPath: nil, origin: .changes)
    let deletedFile = GitCommitDetail.File(
      path: "Sources/removed.swift", originalPath: nil, status: .deleted,
      counts: GitLineCounts(added: 0, deleted: 3), isBinary: false)
    let deletedHeader = DiffFileHeader(
      EditorDiff.Key(root: "/r", path: "Sources/removed.swift", kind: .commit(commit)),
      facts: .commit(deletedFile), mark: .none)
    XCTAssertEqual(deletedHeader.badge, .deleted)
    XCTAssertFalse(deletedHeader.canOpenFile)

    let picture = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: deletedHeader, lineCounts: deletedFile.counts, navigation: .path,
        unresolvedCount: 0, stageState: nil, style: .review, collapsed: false, rulesTop: true,
        language: .ja),
      hovered: nil, width: 900)
    XCTAssertNil(headerButtons(in: picture)[.openFile], "削除ファイルは「開く」を押せない")
  }

  /// コミット見出しの行数（`DiffFileHeader.Subject.lineCounts`）はテキストファイルでは数値を返し、バイナリ・未取得では nil を返す。
  func testCommitSubjectLineCountsOmitsBinaryAndReturnsTextCounts() throws {
    let repo = try TempGitRepo()
    let parentOid = repo.head()
    try repo.write("text.txt", "line 1\nline 2\n")
    try Data([0x00, 0xFF, 0x10]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "text and binary"]).isSuccess)
    let commitOid = repo.head()

    let store = CommitDetailStore(root: repo.root)
    store.isLive = true
    defer { store.invalidate() }
    store.load(commitOid)
    pumpMain(until: { store.detail(oid: commitOid) != nil }, "コミット詳細を読み込む")

    let scm = ScmPanel(root: repo.root, commitDetails: store)
    let commit = EditorDiff.CommitDiff(
      oid: commitOid, parent: parentOid, originalPath: nil, origin: .changes)
    let textSubject = DiffFileHeader.Subject(
      key: EditorDiff.Key(root: repo.root, path: "text.txt", kind: .commit(commit)),
      usesDocument: false, mark: .none)
    let binarySubject = DiffFileHeader.Subject(
      key: EditorDiff.Key(root: repo.root, path: "bin.dat", kind: .commit(commit)),
      usesDocument: false, mark: .none)
    let missingCommit = EditorDiff.CommitDiff(
      oid: "0000000000000000000000000000000000000000", parent: nil, originalPath: nil,
      origin: .changes)
    let missingSubject = DiffFileHeader.Subject(
      key: EditorDiff.Key(root: repo.root, path: "text.txt", kind: .commit(missingCommit)),
      usesDocument: false, mark: .none)

    XCTAssertEqual(
      textSubject.lineCounts(scm: scm, commitDetails: store), GitLineCounts(added: 2, deleted: 0))
    XCTAssertNil(binarySubject.lineCounts(scm: scm, commitDetails: store), "バイナリは行数を出さない")
    XCTAssertNil(missingSubject.lineCounts(scm: scm, commitDetails: store), "詳細未取得は nil")
  }
}
