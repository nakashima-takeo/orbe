import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffStageTests {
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

    let unstageID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .unstage })
    diff.surface(leftSurface, didPressGutterButton: unstageID)
    pumpMain(
      until: { pane.scm.control.operations.isEmpty && pane.scm.changes.staged.isEmpty },
      "未保存のままステージ済み部分解除が成功")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertTrue(document.isDirty, "未保存編集は失われない")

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

    try verifyOneSidedDiscard(
      path: "untracked.txt", afterPartial: "u2\n", tab: tab, pane: pane)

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

  func testPartialDiscardTrashBoundariesForFullTrackedEmptyUntrackedAndDU() throws {
    try repo.write("a.txt", "only-one-replaced\n")
    try repo.write("empty.txt", "")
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

  func testMissingWorktreePartialDiscardRestoreAndStagedDeletionUnstage() throws {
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
