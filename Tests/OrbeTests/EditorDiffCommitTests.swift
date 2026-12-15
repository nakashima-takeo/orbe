import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// コミット差分の出どころ（`EditorDiffCommit`）と `EditorDiffList.prepareToShow()` のファイル区画基準ガード。
///
/// 壊れると何が起きるか。初回コミットで親が無いのに失敗扱いになる、rename されたファイルの古い側が元パスではなく空になる、
/// バイナリ・不在パス・サブモジュールで誤った解決やクラッシュが起きる、未キャッシュコミット展開時（`files: []`＋`lead` →
/// 非同期 `setFiles`）に初回ファイル区画の色待ちが発火しない。
@MainActor
final class EditorDiffCommitTests: OrbeTestCase {
  /// 通常コミット（変更・追加・削除・rename）と初回コミット（`parent == nil`）の解決を実 git で検証する。
  func testCommitDiffResolvesInitialRenameAndDeletion() throws {
    let repo = try TempGitRepo()
    let initialOid = repo.head()

    let initialCommit = EditorDiff.CommitDiff(
      oid: initialOid, parent: nil, originalPath: nil, origin: .changes)
    let initialSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "a.txt", kind: .commit(initialCommit)),
      commit: initialCommit)
    guard case .revisions(let initialTexts, let initialSub) = waitResolution(initialSource) else {
      return XCTFail("初回コミットは .revisions になる")
    }
    XCTAssertNil(initialTexts.old)
    XCTAssertEqual(initialTexts.new, "one\n")
    XCTAssertFalse(initialSub)

    XCTAssertTrue(repo.git(["mv", "a.txt", "renamed.txt"]).isSuccess)
    try repo.write("renamed.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("added.txt", "added\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second"]).isSuccess)
    let secondOid = repo.head()

    let renameCommit = EditorDiff.CommitDiff(
      oid: secondOid, parent: initialOid, originalPath: "a.txt", origin: .changes)
    let renameSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "renamed.txt", kind: .commit(renameCommit)),
      commit: renameCommit)
    guard case .revisions(let renameTexts, _) = waitResolution(renameSource) else {
      return XCTFail("rename は .revisions になる")
    }
    XCTAssertEqual(renameTexts.old, "one\n")
    XCTAssertEqual(renameTexts.new, "one\nTWO\nthree\nfour\n")

    XCTAssertTrue(repo.git(["rm", "-q", "added.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "delete added"]).isSuccess)
    let thirdOid = repo.head()
    let delCommit = EditorDiff.CommitDiff(
      oid: thirdOid, parent: secondOid, originalPath: nil, origin: .changes)
    let delSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "added.txt", kind: .commit(delCommit)),
      commit: delCommit)
    guard case .revisions(let delTexts, _) = waitResolution(delSource) else {
      return XCTFail("削除は .revisions になる")
    }
    XCTAssertEqual(delTexts.old, "added\n")
    XCTAssertNil(delTexts.new)
  }

  /// バイナリと両側不在パスはそれぞれ `.notText` / `.nowhere`（文言 `.editorDiffNowhereCommit`）になる。
  func testCommitDiffReportsBinaryAndNowhereUnavailable() throws {
    let repo = try TempGitRepo()
    let parentOid = repo.head()
    try Data([0x00, 0xFF, 0x10]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "binary"]).isSuccess)
    let commitOid = repo.head()

    let commit = EditorDiff.CommitDiff(
      oid: commitOid, parent: parentOid, originalPath: nil, origin: .changes)
    let binSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "bin.dat", kind: .commit(commit)),
      commit: commit)
    guard case .unavailable(.notText) = waitResolution(binSource) else {
      return XCTFail("バイナリは .unavailable(.notText)")
    }

    let missingSource = EditorDiffCommit(
      id: EditorDiff.Key(root: repo.root, path: "no-such.txt", kind: .commit(commit)),
      commit: commit)
    guard case .unavailable(.nowhere) = waitResolution(missingSource) else {
      return XCTFail("両側不在は .unavailable(.nowhere)")
    }
    XCTAssertEqual(
      EditorDiff.Unavailable.nowhere.notice(.commit(commit)), .editorDiffNowhereCommit)
  }

  /// コミット差分の純関数 `EditorDiff.resolution(old:new:)` はサブモジュールと置換を正しく扱う。
  func testSharedResolutionHandlesSubmoduleAndReplacement() {
    let subOld = GitVersionText.submodule("1111111")
    let subNew = GitVersionText.submodule("2222222")
    if case .revisions(let texts, let isSub) = EditorDiff.resolution(old: subOld, new: subNew) {
      XCTAssertEqual(texts.old, "Subproject commit 1111111")
      XCTAssertEqual(texts.new, "Subproject commit 2222222")
      XCTAssertTrue(isSub)
    } else {
      XCTFail("サブモジュール同士は .revisions(isSubmodule: true)")
    }

    let fileData = GitVersionText.present(Data("hello\n".utf8))
    if case .revisionsReplacing(let texts, let isSub) = EditorDiff.resolution(
      old: fileData, new: subNew)
    {
      XCTAssertEqual(texts.old, "hello\n")
      XCTAssertEqual(texts.new, "Subproject commit 2222222")
      XCTAssertTrue(isSub)
    } else {
      XCTFail("ファイルとサブモジュールの置換は .revisionsReplacing(isSubmodule: true)")
    }
  }

  /// 未キャッシュコミット展開時（`files: []`＋先頭 `lead` → 非同期 `setFiles`）に、`prepareToShow()` が
  /// 先頭 `lead` だけの間は `firstShow` を確定せず、ファイル区画が入った初回に一括用意と色待ちを確定する。
  func testPrepareToShowWaitsUntilFileSectionIsVisible() throws {
    let repo = try TempGitRepo()
    let store = CommitDetailStore(root: repo.root)
    defer { store.invalidate() }
    let summary = CommitSummary(
      oid: repo.head(), subject: "initial", author: "A", authoredAt: nil, isMerge: false,
      isUnpushed: false)
    let lead = CommitOverviewZone(
      summary: summary, store: store, isUnpushed: { false }, language: { .ja })
    let surfaces = EditorSurfaces(queriesRoot: nil)
    let list = try EditorDiffList(
      shape: .files, lead: lead, files: [], usesActionGutter: false, surfaces: surfaces,
      documentStack: { _ in preconditionFailure("commit diff uses revisions") },
      makeDiff: { key in
        try EditorDiff(
          id: key,
          documents: EditorDiff.Documents(
            open: { _ in preconditionFailure("commit diff uses revisions") }, switched: { _ in }),
          surfaces: surfaces)
      })
    defer { list.close() }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 400, right: 400))
    list.prepareToShow()
    XCTAssertNil(list.firstShow, "先頭 lead のみ見えている間は firstShow を確定しない")

    let fileKey = EditorDiff.Key(
      root: repo.root, path: "a.txt",
      kind: .commit(
        EditorDiff.CommitDiff(oid: repo.head(), parent: nil, originalPath: nil, origin: .changes)))
    list.setFiles([fileKey])
    list.prepareToShow()
    XCTAssertNotNil(list.firstShow, "ファイル区画が入って見えた初回で firstShow が確定する")
    XCTAssertTrue(list.firstShow?.keys.contains(fileKey) == true)
    XCTAssertFalse(list.usesActionGutter)
    XCTAssertEqual(list.prepared[fileKey]?.usesStageGutter, false)
  }

  private func waitResolution(_ source: EditorDiffCommit) -> EditorDiff.Resolution {
    var latest = source.resolve()
    if !source.isCaughtUp {
      source.onChange = { _ in latest = source.resolve() }
      pumpMain(until: { source.isCaughtUp }, "コミット版の解決")
      latest = source.resolve()
    }
    return latest
  }
}
