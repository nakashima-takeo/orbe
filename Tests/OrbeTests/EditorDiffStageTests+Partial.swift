import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分の部分操作（ステージ・解除・破棄）の実 git E2E・BOM 統合・`filesDidChange` 即時追従・不動解除テスト。
extension EditorDiffStageTests {
  struct OpenedAllChanges {
    let list: EditorDiffList
    let diff: EditorDiff
    let key: EditorDiff.Key
  }

  /// `.allChanges` 一覧でハンク単位・行選択バナー経由の部分ステージ／部分解除／部分破棄を実 git で回し、
  /// 左列件数・区分・見出し進捗リング・ガター・行選択自動解除が即座に追従することを検証する。
  func testAllChangesHunkAndSelectedLinesStageUnstageAndDiscardEndToEnd() throws {
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "EDIT 1"
    lines[9] = "EDIT 9A\nEDIT 9B"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 1280, height: 600)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt", waitForSide: true)
    XCTAssertEqual(
      pane.stageState(for: opened.key, diff: opened.diff),
      .unstaged(canStage: true, canDiscard: true))

    // 1. 1 つ目のハンク（1 行目）をガターから部分ステージ → 一部ステージ済み＋進捗リング 1/2
    let firstStageID = try XCTUnwrap(
      opened.diff.gutterActions.firstIndex {
        $0.operation == .stage && $0.selection.oldLines == [1]
      })
    opened.diff.surface(try XCTUnwrap(opened.diff.oldSurface), didPressGutterButton: firstStageID)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.staged.map(\.path) == ["a.txt"]
          && pane.scm.changes.changes.map(\.path) == ["a.txt"]
          && opened.diff.stageProgress == DiffStageProgress(staged: 1, total: 2)
      }, "部分ステージ後に左列・3 層・進捗リング 1/2 へ追従")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertEqual(
      pane.stageState(for: opened.key, diff: opened.diff),
      .partial(DiffStageProgress(staged: 1, total: 2), canStage: true))
    XCTAssertTrue(repo.git(["show", ":a.txt"]).stdoutText.contains("EDIT 1"))
    XCTAssertFalse(repo.git(["show", ":a.txt"]).stdoutText.contains("EDIT 9A"))

    // 2〜4. 選択バナー経由の部分ステージ → 残り未ステージの破棄 → ステージ済みの部分解除
    try verifySelectedLineStageThenDiscardAndUnstage(pane: pane, opened: opened)
  }

  private func verifySelectedLineStageThenDiscardAndUnstage(
    pane: EditorPaneView, opened: OpenedAllChanges
  ) throws {
    let (list, diff, fileKey) = (opened.list, opened.diff, opened.key)
    let leftSurface = try XCTUnwrap(diff.oldSurface)
    let rightSurface = try XCTUnwrap(diff.newSurface)

    // 2. 2 つ目のハンクから削除行（左 9）と追加行 1 行目（右 9: EDIT 9A）を独立選択 → バナーから部分ステージ
    diff.surface(
      leftSurface, didSelectNumbers: .toggle(.document(9), group: DiffStageBucket.unstaged.rawValue)
    )
    diff.surface(
      rightSurface,
      didSelectNumbers: .toggle(.document(9), group: DiffStageBucket.unstaged.rawValue)
    )
    XCTAssertEqual(list.lineSelection?.count, 2, "前提: 左 1 行＋右 1 行の計 2 行を選択中")
    XCTAssertFalse(pane.selectionBannerHost.isHidden)
    list.performSelectedAction(.stage)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && list.lineSelection == nil
          && diff.resolved.layeredIndex?.contains("EDIT 9A") == true
          && diff.isCaughtUp
      }, "行選択バナーから部分ステージして選択自動解除・3 層更新")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertTrue(pane.selectionBannerHost.isHidden)
    XCTAssertFalse(repo.git(["show", ":a.txt"]).stdoutText.contains("EDIT 9B"))

    // 3. 残りの未ステージ行（EDIT 9B）をガターから破棄（確認ダイアログ経由）→ 全ステージ済みへ遷移
    let discardID = try XCTUnwrap(diff.gutterActions.firstIndex { $0.operation == .discard })
    diff.surface(try XCTUnwrap(diff.oldSurface), didPressGutterButton: discardID)
    XCTAssertTrue(pane.confirm.isShown, "部分破棄は必ず確認ダイアログを挟む")
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.staged.map(\.path) == ["a.txt"]
          && pane.scm.changes.changes.isEmpty
          && pane.stageState(for: fileKey, diff: diff) == .staged
      }, "残り破棄後に全ステージ済みへ遷移")
    XCTAssertNil(pane.scm.control.failure)

    // 4. 1 つ目のステージ済みハンクをガターから部分解除 → index から 1 行目だけ戻る
    pumpMain(
      until: {
        diff.isCaughtUp
          && diff.gutterActions.contains(where: {
            $0.operation == .unstage && $0.selection.oldLines == [1]
          })
      }, "解除ボタン準備")
    let unstageID = try XCTUnwrap(
      diff.gutterActions.firstIndex { $0.operation == .unstage && $0.selection.oldLines == [1] })
    diff.surface(try XCTUnwrap(diff.oldSurface), didPressGutterButton: unstageID)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.changes.map(\.path) == ["a.txt"]
          && !self.repo.git(["show", ":a.txt"]).stdoutText.contains("EDIT 1")
      }, "部分解除後に左列・index へ追従")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertTrue(repo.git(["show", ":a.txt"]).stdoutText.contains("EDIT 9A"))
  }

  /// UTF-8 BOM 付きファイルを Changes（作業ツリー・ステージ済み・すべての変更）で開いた際に 0 行目の偽ハンクが出ず、
  /// 部分ステージ・部分破棄・部分解除が動作し、実行後も BOM 保存規則が維持されることを検証する。
  func testUTF8BOMFilePartialOperationsHaveNoFakeLineZeroHunkAndPreserveBOM() throws {
    let bom = Data([0xEF, 0xBB, 0xBF])
    try (bom + Data("first\nsecond\nthird\nfourth\n".utf8)).write(to: repo.url("bom.txt"))
    XCTAssertTrue(repo.git(["add", "bom.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "bom init"]).isSuccess)
    try (bom + Data("first\nSECOND\nthird\nFOURTH\n".utf8)).write(to: repo.url("bom.txt"))

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(until: { pane.scm.changes.changes.map(\.path) == ["bom.txt"] }, "BOM 変更検知")

    let wtDiff = try tab.group.editor.openDiff(key("bom.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { wtDiff.isCaughtUp }, "作業ツリー diff 準備")
    XCTAssertEqual(
      wtDiff.applied?.plan.changeHunks,
      [LineHunk(old: 1..<2, new: 1..<2), LineHunk(old: 3..<4, new: 3..<4)],
      "0 行目に BOM 由来の偽ハンクが出ない")

    let opened = try openAllChangesPane(pane, path: "bom.txt")
    let stage1 = try XCTUnwrap(
      opened.diff.gutterActions.firstIndex {
        $0.operation == .stage && $0.selection.oldLines == [1]
      })
    opened.diff.surface(try XCTUnwrap(opened.diff.newSurface), didPressGutterButton: stage1)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.staged.map(\.path) == ["bom.txt"]
          && opened.diff.resolved.layeredIndex?.contains("SECOND") == true
          && opened.diff.isCaughtUp
      }, "BOM 部分ステージ後に 3 層へ追従")
    assertBOMBytes(
      repo.git(["cat-file", "-p", ":bom.txt"]).stdout, bom: bom,
      body: "first\nSECOND\nthird\nfourth\n", label: "部分ステージ後の index")

    try verifyBOMDiscardAndStagedUnstage(tab: tab, pane: pane, allDiff: opened.diff, bom: bom)
  }

  private func verifyBOMDiscardAndStagedUnstage(
    tab: WorkspaceTab, pane: EditorPaneView, allDiff: EditorDiff, bom: Data
  ) throws {
    let discard3 = try XCTUnwrap(
      allDiff.gutterActions.firstIndex { $0.operation == .discard && $0.selection.oldLines == [3] })
    allDiff.surface(try XCTUnwrap(allDiff.newSurface), didPressGutterButton: discard3)
    XCTAssertTrue(pane.confirm.isShown)
    pane.confirm.confirm()
    pumpMain(
      until: { pane.scm.control.operations.isEmpty && pane.scm.changes.changes.isEmpty },
      "BOM 部分破棄完了")
    XCTAssertNil(pane.scm.control.failure)
    assertBOMBytes(
      try Data(contentsOf: repo.url("bom.txt")), bom: bom,
      body: "first\nSECOND\nthird\nfourth\n", label: "部分破棄後の作業ツリー")

    let stagedDiff = try tab.group.editor.openDiff(key("bom.txt", .staged))
    pumpMain(until: { stagedDiff.isCaughtUp }, "ステージ済み diff 準備")
    XCTAssertEqual(
      stagedDiff.applied?.plan.changeHunks, [LineHunk(old: 1..<2, new: 1..<2)],
      "ステージ済み diff でも 0 行目偽ハンクが出ない")
    let unstage1 = try XCTUnwrap(
      stagedDiff.gutterActions.firstIndex { $0.operation == .unstage })
    stagedDiff.surface(try XCTUnwrap(stagedDiff.newSurface), didPressGutterButton: unstage1)
    pumpMain(
      until: { pane.scm.control.operations.isEmpty && pane.scm.changes.staged.isEmpty },
      "BOM 部分解除完了")
    XCTAssertNil(pane.scm.control.failure)
    assertBOMBytes(
      repo.git(["cat-file", "-p", ":bom.txt"]).stdout, bom: bom,
      body: "first\nsecond\nthird\nfourth\n", label: "部分解除後の index")
  }

  private func assertBOMBytes(_ data: Data, bom: Data, body: String, label: String) {
    XCTAssertTrue(data.starts(with: bom), "\(label) に BOM が残る")
    XCTAssertEqual(data.dropFirst(3), Data(body.utf8), "\(label) の本文が一致")
  }

  /// `discardPartial` 成功直後に `filesDidChange` が対象フルパスで即時発火し、
  /// FSEvents を待たずに `DocumentLink.reconcileWithDisk()` が文書本文を追従させることを検証する。
  func testDiscardPartialNotifiesFilesDidChangeAndReconcilesDocumentImmediately() throws {
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "CHANGED 1"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    let (tab, _) = makeTab()
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.isCaughtUp }, "作業ツリー diff 準備")
    let document = try XCTUnwrap(diff.document)

    let files = RootFiles.shared(for: repo.root)
    let spy = FilesChangeSpy()
    files.addObserver(spy)
    defer { files.removeObserver(spy) }

    let discardAction = try XCTUnwrap(diff.gutterActions.first { $0.operation == .discard })
    guard case .ready(.discard(let request, _)) = diff.preparePartial(discardAction) else {
      return XCTFail("期待値構築は ready(.discard) になるはず")
    }

    var completed = false
    var failure: GitWriteFailure?
    var sawNotificationAtCompletion = false
    let expectedFullPath = GitWorktreeRoot.normalizedPath(evenIfMissing: repo.url("a.txt").path)
    files.discardPartial(request) { result in
      failure = result
      sawNotificationAtCompletion = spy.changes.contains { $0.includes(expectedFullPath) }
      completed = true
    }
    pumpMain(until: { completed }, "discardPartial 完了")
    XCTAssertNil(failure)
    XCTAssertTrue(sawNotificationAtCompletion, "完了時点で対象パスの filesDidChange が即時発火済み")
    XCTAssertEqual(
      bodyText(document), (0..<12).map { "line \($0)" }.joined(separator: "\n") + "\n",
      "DocumentLink.reconcileWithDisk() が即座に文書本文を戻す")
  }

  /// 完了条件 3（不動解除）: 並列「すべての変更」で「＋」ボタンの座標へポインタを固定してクリック →
  /// ポインタを 1pt も動かさずにステージ完了後に同じ座標で「✓（ホバーで −）」へ切り替わり、
  /// そのまま同じ座標のクリックで解除できることを検証する。
  func testStationaryClickStagesThenUnstagesAtSamePointerCoordinate() throws {
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "EDIT 1"
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")

    let (tab, rawWindow) = makeTab(width: 1440, height: 600)
    let window = try XCTUnwrap(rawWindow as? OrbeWindowFake)
    window.isKey = true
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt", waitForSide: true)
    let stack = try XCTUnwrap(opened.list.stack as? MetalSurfaceStack)
    let leftSurface = try XCTUnwrap(opened.diff.oldSurface as? MetalTextSurface)
    let stackView = stack.place.view
    pane.layoutSubtreeIfNeeded()
    stack.place.flush()

    // 「＋」ボタン（trailing スロット: ガター左端 + 38pt）の座標を 1 点に固定する
    let plusPoint = CGPoint(
      x: stack.split.left + 38,
      y: Theme.Layout.editorDiffHeader + CGFloat(leftSurface.rows.y(ofLine: 1))
        + leftSurface.config.lineHeight * 0.5)
    window.pointer = stackView.convert(plusPoint, to: nil)
    stackView.refreshPointer()

    let stageHoverID = try XCTUnwrap(leftSurface.gutterButtonHover, "ホバーが ＋ ボタンに当たる")
    XCTAssertEqual(opened.diff.gutterActions[stageHoverID].operation, .stage)

    // 1 回目のクリック（ポインタ不動）→ 部分ステージ実行
    try click(view: stackView, window: window, at: plusPoint)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.staged.map(\.path) == ["a.txt"]
          && pane.scm.changes.changes.isEmpty
          && opened.diff.isCaughtUp
          && leftSurface.gutterButtonHover.map({ opened.diff.gutterActions[$0].operation })
            == .unstage
      }, "ステージ完了後にポインタ不動のまま同じ座標のホバーが −（解除）へ切り替わる")

    // 2 回目のクリック（同じ座標のまま）→ 即座に部分解除される
    try click(view: stackView, window: window, at: plusPoint)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && pane.scm.changes.staged.isEmpty
          && pane.scm.changes.changes.map(\.path) == ["a.txt"]
      }, "同じ座標の 2 回目クリックで即座に解除")
  }

  /// リネーム済みファイル（`R.` / `RM`）で `EditorDiff+Partial` が `originalPath` の HEAD と照合して
  /// ガターから部分解除を実行できることを検証する。
  func testRenamePartialUnstageResolvesOriginalPathThroughEditorDiff() throws {
    XCTAssertTrue(repo.git(["mv", "a.txt", "renamed.txt"]).isSuccess)
    var lines = (0..<12).map { "line \($0)" }
    lines[1] = "STAGED_RENAME_1"
    lines[9] = "STAGED_RENAME_9"
    try repo.write("renamed.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "renamed.txt"]).isSuccess)

    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "renamed.txt")
    let unstageFirst = try XCTUnwrap(
      opened.diff.gutterActions.firstIndex {
        $0.operation == .unstage && $0.selection.oldLines == [1]
      })
    opened.diff.surface(try XCTUnwrap(opened.diff.newSurface), didPressGutterButton: unstageFirst)
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty
          && !self.repo.git(["show", ":renamed.txt"]).stdoutText.contains("STAGED_RENAME_1")
      }, "リネーム済みファイルの 1 ハンクだけ部分解除")
    XCTAssertNil(pane.scm.control.failure)
    XCTAssertTrue(
      repo.git(["show", ":renamed.txt"]).stdoutText.contains("STAGED_RENAME_9"),
      "解除しなかった 2 つ目のハンクは index に残る")
  }

  func openAllChangesPane(
    _ pane: EditorPaneView, path: String, waitForSide: Bool = false
  ) throws -> OpenedAllChanges {
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(
      until: {
        pane.scm.changes.staged.contains(where: { $0.path == path })
          || pane.scm.changes.changes.contains(where: { $0.path == path })
      }, "左列に \(path) が出る")
    pane.openScmList(.allChanges, .browse)
    let fileKey = key(path, .allChanges)
    pumpMain(
      until: {
        guard let diff = pane.diffList?.diff(of: fileKey), diff.isCaughtUp else { return false }
        return !waitForSide || diff.oldSurface != nil
      }, "すべての変更 \(path) の準備")
    let list = try XCTUnwrap(pane.diffList)
    let diff = try XCTUnwrap(list.diff(of: fileKey))
    return OpenedAllChanges(list: list, diff: diff, key: fileKey)
  }

  private func click(view: NSView, window: NSWindow, at localPoint: CGPoint) throws {
    let windowPoint = view.convert(localPoint, to: nil)
    let down = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: windowPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
      ))
    let up = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: windowPoint, modifierFlags: [], timestamp: 0.01,
        windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0
      ))
    view.mouseDown(with: down)
    view.mouseUp(with: up)
  }
}

@MainActor
private final class FilesChangeSpy: RootFilesObserver {
  var changes: [RootFiles.Change] = []
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    changes.append(change)
  }
  func rootFilesStatusDidChange(_ files: RootFiles) {}
  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}
}
