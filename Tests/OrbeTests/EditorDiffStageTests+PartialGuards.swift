import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分の部分操作における 3 分類ガード（未保存・外部変更衝突・非 UTF-8 化）・未保存時の解除成功・
/// 常時確認破棄（キャンセル不変・確定実行・末尾 `\n` 終端未追跡／`git add -N` のゴミ箱判定 vs 書き換え判定）の統合テスト。
extension EditorDiffStageTests {
  /// 未保存・外部変更衝突・非 UTF-8 化の 3 分類ガードが `isDiskChanged` 先判定で正確に失敗札へ流れ、
  /// 未保存状態のままでもステージ済み側の部分解除は成功することを検証する。
  func testThreeWayGuardsAndUnsavedPartialUnstageSuccess() throws {
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "STAGED 1"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    lines[9] = "UNSTAGED 9"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 1280, height: 540)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt", waitForSide: true)
    let diff = opened.diff
    pumpMain(until: { diff.stageProgress == DiffStageProgress(staged: 1, total: 2) }, "3 層進捗 1/2")
    let document = try XCTUnwrap(diff.document)
    let leftSurface = try XCTUnwrap(diff.oldSurface)

    // 1. !isDiskChanged && isDirty → 未ステージ部分ステージ・部分破棄は .unsavedForPartial で拒否
    document.surface.replaceAll(with: bodyText(document) + "// unsaved edit\n")
    XCTAssertTrue(document.isDirty)
    XCTAssertFalse(document.isDiskChanged)
    pumpMain(until: { document.hunksAreCurrent }, "編集後ハンク計算")

    let unstagedStageID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .stage })
    let unstagedDiscardID = try XCTUnwrap(
      diff.gutterActions.firstIndex { $0.operation == .discard })
    diff.surface(leftSurface, didPressGutterButton: unstagedStageID)
    XCTAssertEqual(
      pane.scm.control.failure, SourceControl.Failure(kind: .stage, cause: .unsavedForPartial))
    XCTAssertTrue(
      ScmFailureText.card(try XCTUnwrap(pane.scm.control.failure), .ja)?.contains("未保存の変更があります")
        == true)
    diff.surface(leftSurface, didPressGutterButton: unstagedDiscardID)
    XCTAssertFalse(pane.confirm.isShown, "未保存ガードで破棄確認は開かない")
    XCTAssertEqual(
      pane.scm.control.failure, SourceControl.Failure(kind: .discard, cause: .unsavedForPartial))

    // 2. 未保存状態でもステージ済み側の部分解除（HEAD ↔ index）はそのまま成功する
    let unstageID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .unstage })
    diff.surface(leftSurface, didPressGutterButton: unstageID)
    pumpMain(
      until: { pane.scm.control.operations.isEmpty && pane.scm.changes.staged.isEmpty },
      "未保存のままステージ済み部分解除が成功")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertTrue(document.isDirty, "未保存編集は失われない")

    // 3・4. 外部変更衝突と未編集非 UTF-8 化の 2 分類を検証
    try verifyDiskChangedAndNonUTF8Guards(pane: pane, diff: diff, document: document)
  }

  private func verifyDiskChangedAndNonUTF8Guards(
    pane: EditorPaneView, diff: EditorDiff, document: EditorDocument
  ) throws {
    let leftSurface = try XCTUnwrap(diff.oldSurface)
    try repo.write("a.txt", "external change on disk\n")
    document.reconcileWithDisk()
    XCTAssertTrue(document.isDiskChanged)
    XCTAssertTrue(document.isDirty)
    let stageAfterConflict = try XCTUnwrap(
      diff.gutterActions.firstIndex { $0.operation == .stage })
    diff.surface(leftSurface, didPressGutterButton: stageAfterConflict)
    XCTAssertEqual(
      pane.scm.control.failure,
      SourceControl.Failure(kind: .stage, cause: .diskChangedForPartial))
    XCTAssertTrue(
      ScmFailureText.card(try XCTUnwrap(pane.scm.control.failure), .ja)?.contains("外部で変更されています")
        == true)

    // 未編集（保存済み）でディスクが非 UTF-8 化 → .unsupportedForPartial（保存を促さない）
    try document.save(force: true)
    XCTAssertFalse(document.isDirty)
    XCTAssertFalse(document.isDiskChanged)
    try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: repo.url("a.txt"))
    document.reconcileWithDisk()
    XCTAssertTrue(document.isDiskChanged)
    XCTAssertFalse(document.isDirty)
    let action = try XCTUnwrap(diff.gutterActions.first { $0.operation == .stage })
    XCTAssertEqual(diff.preparePartial(action), .rejected(.git(.unsupportedForPartial)))
  }

  /// 常時確認破棄: 通常追跡・末尾 `\n` 終端の未追跡・末尾 `\n` 終端の `git add -N` ファイルで、
  /// 確認キャンセルは不変、一部選択は通常書き換え、全実体行選択はゴミ箱移動文言＋実行となることを検証する。
  func testAlwaysConfirmDiscardTrackedUntrackedAndIntentToAddTrashVsRewrite() throws {
    var trackedLines = (0..<12).map { "line \($0)" }
    trackedLines[1] = "CHANGED 1"
    let trackedEdited = trackedLines.joined(separator: "\n") + "\n"
    try repo.write("a.txt", trackedEdited)
    try repo.write("untracked.txt", "u1\nu2\n")
    try repo.write("ita.txt", "i1\ni2\n")
    XCTAssertTrue(repo.git(["add", "-N", "ita.txt"]).isSuccess)

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(until: { pane.scm.changes.changes.count == 3 }, "3 ファイルの変更検知")
    tab.group.editor.selectScreen(.changes)

    // 1. 通常追跡ファイル: 確認キャンセルで不変、確定で実行
    let tracked = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    pumpMain(until: { tracked.isCaughtUp }, "通常追跡 diff 準備")
    let trackedDiscard = try XCTUnwrap(
      tracked.gutterActions.firstIndex { $0.operation == .discard })
    let trackedSurface = try XCTUnwrap(tracked.newSurface)
    tracked.surface(trackedSurface, didPressGutterButton: trackedDiscard)
    XCTAssertEqual(
      pane.confirm.content?.message, L10n.string(.editorScmDiscardPartialMessage, .ja))
    pane.confirm.close(.escape)
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), trackedEdited,
      "キャンセル時は不変")
    tracked.surface(trackedSurface, didPressGutterButton: trackedDiscard)
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && !pane.scm.changes.changes.contains(where: { $0.path == "a.txt" })
      }, "通常追跡の部分破棄完了")

    // 2. 末尾 \n 終端の未追跡ファイル: 一部選択は書き換え、全実体行はゴミ箱移動
    try verifyOneSidedDiscard(
      path: "untracked.txt", afterPartial: "u2\n", tab: tab, pane: pane)

    // 3. 末尾 \n 終端の git add -N ファイル: 一部選択は書き換え、全実体行はゴミ箱移動＋index 除去
    try verifyOneSidedDiscard(path: "ita.txt", afterPartial: "i2\n", tab: tab, pane: pane)
    XCTAssertEqual(
      repo.git(["ls-files", "--", "ita.txt"]).stdoutText, "",
      "git add -N の全行破棄後は index エントリも除去される")
  }

  private func verifyOneSidedDiscard(
    path: String, afterPartial: String, tab: TerminalTab, pane: EditorPaneView
  ) throws {
    let diff = try tab.group.editor.openDiff(key(path, .workingTree))
    pumpMain(until: { diff.isCaughtUp }, "\(path) diff 準備")
    let list = try XCTUnwrap(pane.diffList)
    let surface = try XCTUnwrap(diff.newSurface)

    // 1 行目だけを選択して破棄 → 書き換え文言・確定で 1 行残存
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    list.performSelectedAction(.discard)
    XCTAssertEqual(
      pane.confirm.content?.message, L10n.string(.editorScmDiscardPartialMessage, .ja),
      "\(path): 一部行破棄は書き換え文言")
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && (try? String(contentsOf: self.repo.url(path), encoding: .utf8)) == afterPartial
          && diff.isCaughtUp
      }, "\(path): 一部行破棄で書き換え")
    XCTAssertTrue(FileManager.default.fileExists(atPath: repo.url(path).path))

    // 残りの全実体行をハンク破棄 → ゴミ箱移動文言・キャンセル不変・確定でファイル消滅
    let fullDiscard = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .discard })
    diff.surface(surface, didPressGutterButton: fullDiscard)
    XCTAssertEqual(
      pane.confirm.content?.message, L10n.string(.editorScmDiscardPartialTrashMessage, .ja),
      "\(path): 実体行全選択破棄はゴミ箱移動文言")
    pane.confirm.close(.escape)
    XCTAssertTrue(FileManager.default.fileExists(atPath: repo.url(path).path), "キャンセルで残存")

    diff.surface(surface, didPressGutterButton: fullDiscard)
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && !FileManager.default.fileExists(atPath: self.repo.url(path).path)
      }, "\(path): 全行破棄でゴミ箱移動")
  }
}
