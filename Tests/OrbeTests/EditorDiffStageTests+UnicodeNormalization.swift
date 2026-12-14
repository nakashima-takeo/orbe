import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// NFC ⇄ NFD 変更時の `RootFiles` 通知・3 層表示維持・部分操作非固着の回帰テスト。
extension EditorDiffStageTests {
  /// NFC から NFD への index 更新で `RootFiles.versionDidChange` が発火し、版スナップショットが新バイト列へ追従する。
  func testRootFilesNotifiesVersionChangeOnNFCAndNFDTransition() throws {
    let nfc = "caf\u{E9}\nkeep\n"
    let nfd = "cafe\u{301}\nkeep\n"
    try Data(nfc.utf8).write(to: repo.url("norm.txt"))
    XCTAssertTrue(repo.git(["add", "norm.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "nfc"]).isSuccess)

    let files = repo.files()
    let recorder = RootFilesTests.Recorder()
    let indexVer = RootFiles.Version(path: "norm.txt", revision: .index)
    files.addObserver(recorder, versions: [indexVer])
    pumpMain(until: { files.state(of: indexVer) == .text(nfc) }, "NFC の初回取得")

    recorder.versionChanges = []
    try Data(nfd.utf8).write(to: repo.url("norm.txt"))
    XCTAssertTrue(repo.git(["add", "norm.txt"]).isSuccess)
    files.requestVersionRefresh()
    pumpMain(
      until: { recorder.versionChanges.contains(indexVer) }, "NFC → NFD で versionDidChange 発火")

    XCTAssertEqual(files.state(of: indexVer), .text(nfd))
    XCTAssertNotEqual(files.state(of: indexVer), .text(nfc))
    if case .text(let snap, _) = files.versionSnapshot(of: indexVer) {
      XCTAssertTrue(snap.utf8Equals(nfd))
    } else {
      XCTFail("NFD の .text スナップショットを期待")
    }
  }

  /// NFC → NFD の変更ハンクを部分ステージしても 3 層表示・進捗リング・解除ガターが消失せず、
  /// 続く別行の部分ステージおよび NFC → NFD ハンクの部分解除が `.contentMismatch` で固着しない。
  func testNFCAndNFDPartialStageKeepsLayeredDiffAndDoesNotStickSubsequentOperations() throws {
    let headText = "caf\u{E9}\nkeep\nline3\n"
    let worktreeText = "cafe\u{301}\nkeep\nLINE3\n"
    try Data(headText.utf8).write(to: repo.url("norm.txt"))
    XCTAssertTrue(repo.git(["add", "norm.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "nfc"]).isSuccess)
    try Data(worktreeText.utf8).write(to: repo.url("norm.txt"))

    let (tab, _) = makeTab(width: 1280, height: 540)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "norm.txt", waitForSide: true)
    let diff = opened.diff
    let leftSurface = try XCTUnwrap(diff.oldSurface)

    // 1. 行 0（NFC → NFD）の未ステージハンクを部分ステージ → 3 層・進捗 1/2・解除ガターが出現する。
    let firstStageID = try XCTUnwrap(
      diff.gutterActions.firstIndex { $0.operation == .stage && $0.selection.newLines.contains(0) })
    diff.surface(leftSurface, didPressGutterButton: firstStageID)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && diff.stageProgress == DiffStageProgress(staged: 1, total: 2)
          && diff.isCaughtUp
      }, "NFC→NFD 部分ステージ後に 3 層と進捗 1/2 へ追従")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertEqual(
      repo.git(["cat-file", "blob", ":norm.txt"]).stdout, Data("cafe\u{301}\nkeep\nline3\n".utf8))

    // 2. 続けて別行（行 2）を部分ステージ → contentMismatch で固着せず成功する。
    let secondStageID = try XCTUnwrap(
      diff.gutterActions.firstIndex { $0.operation == .stage && $0.selection.newLines.contains(2) })
    diff.surface(leftSurface, didPressGutterButton: secondStageID)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty && pane.scm.changes.changes.isEmpty
          && diff.stageProgress == nil
          && diff.gutterActions.count == 2
          && diff.gutterActions.allSatisfy { $0.operation == .unstage }
          && diff.isCaughtUp
      }, "別行の部分ステージが固着せず成功し 2 層ステージ済みへ追従")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertEqual(repo.git(["cat-file", "blob", ":norm.txt"]).stdout, Data(worktreeText.utf8))

    // 3. 行 0（NFC → NFD）をステージ済み解除ガターから部分解除 → 成功して行 0 だけ NFC へ戻る。
    let unstageFirstID = try XCTUnwrap(
      diff.gutterActions.firstIndex {
        $0.operation == .unstage && $0.selection.oldLines.contains(0)
      })
    diff.surface(leftSurface, didPressGutterButton: unstageFirstID)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && diff.stageProgress == DiffStageProgress(staged: 1, total: 2)
          && diff.isCaughtUp
      }, "NFC→NFD ハンクの部分解除が成功")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertEqual(
      repo.git(["cat-file", "blob", ":norm.txt"]).stdout, Data("caf\u{E9}\nkeep\nLINE3\n".utf8))
  }
}
