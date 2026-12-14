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
    XCTAssertEqual(
      ScmFailureText.text(try XCTUnwrap(pane.scm.control.failure), .ja),
      L10n.string(.editorScmFailureUnsavedForPartial, .ja))
    XCTAssertNotNil(ScmFailureText.card(try XCTUnwrap(pane.scm.control.failure), .ja))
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
    let discardAfterConflict = try XCTUnwrap(
      diff.gutterActions.firstIndex { $0.operation == .discard })
    diff.surface(leftSurface, didPressGutterButton: stageAfterConflict)
    XCTAssertEqual(
      pane.scm.control.failure,
      SourceControl.Failure(kind: .stage, cause: .diskChangedForPartial))
    XCTAssertEqual(
      ScmFailureText.text(try XCTUnwrap(pane.scm.control.failure), .ja),
      L10n.string(.editorScmFailureDiskChangedForPartial, .ja))
    XCTAssertNotNil(ScmFailureText.card(try XCTUnwrap(pane.scm.control.failure), .ja))
    diff.surface(leftSurface, didPressGutterButton: discardAfterConflict)
    XCTAssertFalse(pane.confirm.isShown, "外部変更衝突時は破棄確認を開かない")
    XCTAssertEqual(
      pane.scm.control.failure,
      SourceControl.Failure(kind: .discard, cause: .diskChangedForPartial))
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "external change on disk\n",
      "衝突拒否でディスクへ書き込まない")

    // 未編集（保存済み）でディスクが非 UTF-8 化 → ガター経由の stage/discard 両方で .unsupportedForPartial
    try document.save(force: true)
    XCTAssertFalse(document.isDirty)
    XCTAssertFalse(document.isDiskChanged)
    try Data([0xFF, 0xFE, 0x00, 0x80]).write(to: repo.url("a.txt"))
    document.reconcileWithDisk()
    XCTAssertTrue(document.isDiskChanged)
    XCTAssertFalse(document.isDirty)
    let stageNonUTF8 = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .stage })
    let discardNonUTF8 = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .discard })
    diff.surface(leftSurface, didPressGutterButton: stageNonUTF8)
    XCTAssertEqual(
      pane.scm.control.failure,
      SourceControl.Failure(kind: .stage, cause: .git(.unsupportedForPartial)))
    diff.surface(leftSurface, didPressGutterButton: discardNonUTF8)
    XCTAssertFalse(pane.confirm.isShown, "非 UTF-8 化ガードで破棄確認を開かない")
    XCTAssertEqual(
      pane.scm.control.failure,
      SourceControl.Failure(kind: .discard, cause: .git(.unsupportedForPartial)))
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
    path: String, afterPartial: String, tab: WorkspaceTab, pane: EditorPaneView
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

  /// 通常追跡ファイルの全行破棄は書き換え（ゴミ箱ではない）、0 バイト未追跡と `DU`（`git rm --cached`）の
  /// 全行破棄はゴミ箱行きになり、`ScmDiscardGate.partialConfirmation` がファイル名と単複タイトルを切り替える。
  func testPartialDiscardTrashBoundariesForFullTrackedEmptyUntrackedAndDU() throws {
    // 1. 通常追跡ファイル全行書き換え → 全行破棄しても書き換え確認文言（trashesFile == false）
    try repo.write("a.txt", "only-one-replaced\n")
    // 2. 0 バイト空の未追跡ファイル → 行 0 の破棄でゴミ箱移動（trashesFile == true）
    try repo.write("empty.txt", "")
    // 3. DU（git rm --cached で作業ツリー残存）→ 未ステージ全行破棄でゴミ箱移動（trashesFile == true）
    try repo.write("du.txt", "d1\nd2\n")
    XCTAssertTrue(repo.git(["add", "du.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "du"]).isSuccess)
    XCTAssertTrue(repo.git(["rm", "--cached", "-q", "du.txt"]).isSuccess)

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(until: { pane.scm.changes.changes.count == 3 }, "3 ファイルの変更検知")
    tab.group.editor.selectScreen(.changes)

    let tracked = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    pumpMain(until: { tracked.isCaughtUp }, "通常追跡準備")
    let trackedDiscard = try XCTUnwrap(
      tracked.gutterActions.first { $0.operation == .discard })
    guard case .ready(.discard(_, let trackedTrashes)) = tracked.preparePartial(trackedDiscard)
    else { return XCTFail("通常追跡の全行破棄は ready(.discard)") }
    XCTAssertFalse(trackedTrashes, "通常追跡ファイルの全行破棄はゴミ箱行きにならない")

    let empty = try tab.group.editor.openDiff(key("empty.txt", .workingTree))
    pumpMain(until: { empty.isCaughtUp }, "0 バイト未追跡準備")
    let emptyDiscard = try XCTUnwrap(empty.gutterActions.firstIndex { $0.operation == .discard })
    empty.surface(try XCTUnwrap(empty.newSurface), didPressGutterButton: emptyDiscard)
    XCTAssertEqual(
      pane.confirm.content?.message, L10n.string(.editorScmDiscardPartialTrashMessage, .ja))
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && !FileManager.default.fileExists(atPath: self.repo.url("empty.txt").path)
      }, "0 バイト未追跡がゴミ箱へ移動")

    let du = try tab.group.editor.openDiff(key("du.txt", .workingTree))
    pumpMain(until: { du.isCaughtUp }, "DU 準備")
    let duDiscard = try XCTUnwrap(du.gutterActions.firstIndex { $0.operation == .discard })
    du.surface(try XCTUnwrap(du.newSurface), didPressGutterButton: duDiscard)
    XCTAssertEqual(
      pane.confirm.content?.message, L10n.string(.editorScmDiscardPartialTrashMessage, .ja),
      "DU の全行破棄はゴミ箱移動確認")
    pane.confirm.close(.escape)

    // 確認タイトルのパス短縮（lastPathComponent）と単複切替
    let single = ScmDiscardGate.partialConfirmation(
      path: "dir/sub/file.swift", lineCount: 1, trashesFile: false, language: .en)
    let plural = ScmDiscardGate.partialConfirmation(
      path: "dir/sub/file.swift", lineCount: 3, trashesFile: true, language: .en)
    XCTAssertEqual(
      single.title, L10n.format(.editorScmDiscardPartialTitleOne, .en, "file.swift", 1))
    XCTAssertEqual(
      plural.title, L10n.format(.editorScmDiscardPartialTitleOther, .en, "file.swift", 3))
    XCTAssertFalse(single.title.contains("dir/sub"))
    XCTAssertNotEqual(single.title, plural.title)
    XCTAssertNotEqual(single.message, plural.message)
  }

  /// 作業ツリー欠損（`.D`）での部分破棄によるファイル復元＋即時文書復帰、および `.allChanges` の
  /// ステージ済み削除（`D.`）での `.layered(.staged)` 末尾センチネル除外＋部分解除を検証する。
  func testMissingWorktreePartialDiscardRestoreAndStagedDeletionUnstage() throws {
    // 1. 作業ツリー削除（.D）を部分破棄で確認実行 → ファイルが作業ツリーへ復元され diff が文書へ戻る
    try FileManager.default.removeItem(at: repo.url("a.txt"))
    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(until: { pane.scm.changes.changes.map(\.path) == ["a.txt"] }, "作業ツリー削除検知")
    let missingDiff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { missingDiff.isCaughtUp }, "欠損 diff 準備")
    XCTAssertNil(missingDiff.document, "前提: 作業ツリー欠損では文書なし")
    let discardID = try XCTUnwrap(missingDiff.gutterActions.firstIndex { $0.operation == .discard })
    missingDiff.surface(try XCTUnwrap(missingDiff.newSurface), didPressGutterButton: discardID)
    XCTAssertTrue(pane.confirm.isShown)
    XCTAssertEqual(
      pane.confirm.content?.message, L10n.string(.editorScmDiscardPartialMessage, .ja),
      "追跡削除の復元はゴミ箱移動確認ではない")
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && FileManager.default.fileExists(atPath: self.repo.url("a.txt").path)
          && missingDiff.document != nil
      }, "部分破棄でファイル復元・文書即時復帰")
    XCTAssertNil(pane.scm.control.failure)

    // 2. ステージ済み削除（D.）を .allChanges で開く → 末尾センチネル除外された全実体行 12 行の解除ボタンで復元
    XCTAssertTrue(repo.git(["rm", "-q", "a.txt"]).isSuccess)
    let opened = try openAllChangesPane(pane, path: "a.txt")
    XCTAssertNil(opened.diff.stageProgress, "D. は片側 0 件のため進捗比 nil")
    let unstageID = try XCTUnwrap(opened.diff.gutterActions.firstIndex { $0.operation == .unstage })
    XCTAssertEqual(opened.diff.gutterActions[unstageID].lineCount, 12, "末尾センチネル行は件数から除外")
    opened.diff.surface(try XCTUnwrap(opened.diff.newSurface), didPressGutterButton: unstageID)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty && pane.scm.changes.staged.isEmpty
          && pane.scm.changes.changes.map(\.path) == ["a.txt"]
      }, "D. の部分解除で index に戻る")
    XCTAssertNil(pane.scm.control.failure)
  }

  /// `matchExpectedBlob` の不一致分岐（版未取得・不在・`intentToAdd`・本文／NFC-NFD 不一致）と一致分岐を検証する。
  func testMatchExpectedBlobMismatches() {
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(snapshot: nil, shownText: "a\n", allowsIntentToAdd: true),
      .failed(.notReady))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .unsupported, shownText: "a\n", allowsIntentToAdd: true),
      .failed(.rejected(.git(.unsupportedForPartial))))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(snapshot: .absent, shownText: "a\n", allowsIntentToAdd: true),
      .failed(.notReady))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .intentToAdd, shownText: nil, allowsIntentToAdd: false),
      .failed(.rejected(.git(.unsupportedForPartial))))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .intentToAdd, shownText: "a\n", allowsIntentToAdd: true),
      .failed(.notReady))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .text("a\n", oid: "abc"), shownText: nil, allowsIntentToAdd: true),
      .failed(.notReady))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .text("a\n", oid: "abc"), shownText: "b\n", allowsIntentToAdd: true),
      .failed(.notReady))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .text("caf\u{E9}\n", oid: "abc"), shownText: "cafe\u{301}\n",
        allowsIntentToAdd: true),
      .failed(.notReady))
    XCTAssertEqual(
      EditorDiff.matchExpectedBlob(
        snapshot: .text("a\n", oid: "abc"), shownText: "a\n", allowsIntentToAdd: true),
      .matched(.blob(oid: "abc")))
  }

  /// 裏計算未完了（`pending == true`）時は `.notReady` となり、`.contentMismatch` を出して一切書き込まない。
  func testPendingNotReadyRefusesPartialWrite() throws {
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "STAGED 1"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    lines[9] = "UNSTAGED 9"
    let worktreeText = lines.joined(separator: "\n") + "\n"
    try repo.write("a.txt", worktreeText)
    let indexBefore = repo.git(["rev-parse", ":a.txt"]).stdoutText

    let (tab, _) = makeTab(width: 1280, height: 540)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt", waitForSide: true)
    let diff = opened.diff
    pumpMain(until: { diff.stageProgress == DiffStageProgress(staged: 1, total: 2) }, "3 層準備")
    let leftSurface = try XCTUnwrap(diff.oldSurface)
    let stageID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .stage })
    let discardID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .discard })
    let unstageID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .unstage })

    diff.pending = true
    for (id, kind) in [
      (stageID, SourceControl.Kind.stage), (discardID, .discard), (unstageID, .unstage),
    ] {
      XCTAssertEqual(diff.preparePartial(diff.gutterActions[id]), .notReady)
      diff.surface(leftSurface, didPressGutterButton: id)
      XCTAssertEqual(
        pane.scm.control.failure, SourceControl.Failure(kind: kind, cause: .git(.contentMismatch)))
      XCTAssertFalse(pane.confirm.isShown)
    }
    XCTAssertTrue(pane.scm.control.operations.isEmpty)
    XCTAssertEqual(repo.git(["rev-parse", ":a.txt"]).stdoutText, indexBefore)
    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), worktreeText)
  }
}
