import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffStageTests {
  func testEscapePriorityOrder() throws {
    try repo.write("a.txt", "CHANGED 0\nline 1\n")
    let (tab, window) = makeTab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.applied?.plan != nil }, "diff 準備")
    let list = try XCTUnwrap(pane.diffList)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    window.makeFirstResponder(list.stack.responder)
    XCTAssertTrue(pane.focusIsInside)

    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    let esc = try makeEscapeEvent(window: window, isRepeat: false)

    pane.confirm.show(
      EditorConfirmContent(title: "確認", message: "本文", confirmTitle: "破棄", label: "破棄"),
      confirm: {})
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "確認ダイアログ優先")
    pane.confirm.close(.escape)

    surface.placed.view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertTrue(
      (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true,
      "前提: firstResponder が IME 変換中")
    XCTAssertNotNil(list.lineSelection, "前提: IME 変換中かつ行選択あり")
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "IME 変換中優先")
    XCTAssertNotNil(list.lineSelection, "IME 変換中は行選択が維持される")
    surface.placed.view.unmarkText()
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))

    pane.commitPopup.open()
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "ポップアップ優先")
    pane.popup.close(.escape)

    pane.sidebar.setOpen(false)
    pumpMain(until: { pane.shell.canOpenItemList }, "左列を閉じ、変更ファイルの一覧を開けるようになる")
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("p")))
    XCTAssertTrue(pane.itemList.isOpen)
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "一覧の器（⌘P）優先")
    pane.itemList.close(.escape)

    pane.sidebar.setOpen(true)
    pumpMain(until: { pane.sideWidth > 0 }, "左列を開く")
    pane.layoutSubtreeIfNeeded()
    let filterField = try findScmFilterField(in: pane.sideHost)
    window.makeFirstResponder(filterField)
    pumpMain(until: { pane.scm.isFilterFocused }, "左列絞り込み欄へフォーカス")
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "左列絞り込み欄フォーカス中は Esc を横取りしない")
    XCTAssertNotNil(list.lineSelection, "上位優先の間は行選択が維持される")
    window.makeFirstResponder(list.stack.responder)
    pumpMain(until: { !pane.scm.isFilterFocused }, "絞り込み欄からフォーカス解除")

    try verifyEscapeClearsBeforeCaretFromSidebarAndSwallowsRepeat(
      pane: pane, list: list, diff: diff, surface: surface, window: window)
  }

  private func findScmFilterField(in root: NSView) throws -> NSView {
    func collect(_ view: NSView) -> [NSView] {
      (view is EditorTextField.Field ? [view] : []) + view.subviews.flatMap(collect)
    }
    return try XCTUnwrap(collect(root).first, "ソース管理パネルの絞り込み欄が見つかる")
  }

  private func verifyEscapeClearsBeforeCaretFromSidebarAndSwallowsRepeat(
    pane: EditorPaneView, list: EditorDiffList, diff: EditorDiff, surface: MetalTextSurface,
    window: NSWindow
  ) throws {
    let esc = try makeEscapeEvent(window: window, isRepeat: false)
    let escRepeat = try makeEscapeEvent(window: window, isRepeat: true)

    surface.selectedRange = NSRange(location: 0, length: 4)
    window.makeFirstResponder(list.stack.responder)
    XCTAssertTrue(pane.handleDiffEscapeKey(esc), "行選択を本文選択より先に消費")
    XCTAssertNil(list.lineSelection)
    XCTAssertEqual(surface.selectedRange, NSRange(location: 0, length: 4), "本文選択は消えない")
    XCTAssertTrue(pane.keyRepeatIsSwallowed(escRepeat), "押し続け Esc リピートを消費する")
    XCTAssertFalse(pane.keyRepeatIsSwallowed(esc), "非リピート Esc で消費状態が解ける")

    window.makeFirstResponder(pane.scmList.list)
    XCTAssertTrue(pane.focusIsInSourceControl)
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertTrue(pane.handleDiffEscapeKey(esc), "左列フォーカス中でも行選択を解除できる")
    XCTAssertNil(list.lineSelection)
  }

  private func makeEscapeEvent(window: NSWindow, isRepeat: Bool) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: isRepeat, keyCode: 53))
  }

  func testBannerButtonsAndEscapeForgetTheRevealedSection() throws {
    try repo.write("a.txt", "CHANGED 0\nline 1\n")
    let (tab, window) = makeTab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.applied != nil }, "diff 準備")
    let stack = try XCTUnwrap(pane.diffList?.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    window.makeFirstResponder(stack.responder)
    let esc = try makeEscapeEvent(window: window, isRepeat: false)
    let operations: [(String, () -> Void)] = [
      ("Esc", { XCTAssertTrue(pane.handleDiffEscapeKey(esc), "前提: 選択を解く") }),
      ("選択を解除", { pane.selectionBannerRoot().onClear() }),
      ("選択した行をステージ", { pane.selectionBannerRoot().onAction(.stage) }),
    ]
    for (name, operate) in operations {
      diff.surface(
        surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
      surface.reveal(from: RowPosition(line: 0), to: RowPosition(line: 1), policy: .minimal)
      stack.place.flush()
      XCTAssertNotNil(stack.revealed, "前提: \(name)")
      operate()
      stack.place.flush()
      XCTAssertNil(stack.revealed, name)
    }
  }

  func testSelectionBannerAtCollapsedBottomEndReturnsToExactPositionOnClear() throws {
    let lines = (0..<60).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    try repo.write("z.txt", "z0\n")
    XCTAssertTrue(repo.git(["add", "a.txt", "z.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "two"]).isSuccess)
    var changed = lines
    changed[55] = "CHANGED 55"
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
    try repo.write("z.txt", "Z0\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt")
    opened.diff.openFolds(opened.diff.folding.placed.map(\.old))
    opened.list.setCollapsed(true, of: key("z.txt", .allChanges))
    pane.layoutSubtreeIfNeeded()
    let stack = try XCTUnwrap(opened.list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    let maxY = max(0, stack.limits().lastTop)
    stack.placePosition(SIMD2(0, maxY))
    stack.place.flush()
    let bottomY = stack.verticalPosition
    XCTAssertGreaterThan(bottomY, 100, "前提: 畳まれた末尾区画の下端までスクロールしている")

    opened.diff.surface(
      surface, didSelectNumbers: .toggle(.document(55), group: DiffStageBucket.unstaged.rawValue))
    stack.place.flush()
    XCTAssertEqual(
      stack.verticalPosition, bottomY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "同一取引で frame が 32pt 縮むため最下端でも +32pt 補正がクランプされない")
    opened.list.clearLineSelection()
    stack.place.flush()
    XCTAssertEqual(
      stack.verticalPosition, bottomY, accuracy: 1.0, "解除時は元の最下端位置へ正確に戻る")
  }

  func testDocumentReceiveHunkUpdateDuringLineSelectionDoesNotCrashAndClearsBanner() throws {
    let lines = (0..<60).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "many"]).isSuccess)
    var changed = lines
    for i in stride(from: 0, to: lines.count, by: 4) { changed[i] = "CHANGED \(i)" }
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    pane.isHidden = true
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { diff.content == .ready && diff.applied?.plan != nil && diff.placement == .placed },
      "非表示 pane で diff 準備完了")
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let document = try XCTUnwrap(diff.document)
    XCTAssertFalse(diff.hasBeenShown, "前提: 初回 prepareToShow 未実行")

    let row24ContentY = try XCTUnwrap(
      surface.contentTop(of: .document(24), group: DiffStageBucket.unstaged.rawValue))
    stack.placePosition(SIMD2(0, max(60, row24ContentY - 100)))
    stack.place.flush()
    let beforeScrollY = stack.verticalPosition

    diff.surface(
      surface, didSelectNumbers: .toggle(.document(24), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNotNil(list.lineSelection, "前提: 行選択あり")
    XCTAssertFalse(pane.selectionBannerHost.isHidden, "前提: バナー表示中")
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0)
    XCTAssertFalse(diff.hasBeenShown, "前提: まだ非表示なので hasBeenShown は false")

    pane.isHidden = false
    XCTAssertTrue(pane.isFaceVisible)
    XCTAssertFalse(diff.hasBeenShown)

    var updatedBase = lines
    updatedBase[58] = "BASE 58"
    document.baseline = updatedBase.joined(separator: "\n") + "\n"
    XCTAssertTrue(document.waitUntilCaughtUp(), "receive() 内でクラッシュせず追いつく")

    XCTAssertNil(list.lineSelection, "ハンク更新で行選択が解除される")
    XCTAssertTrue(pane.selectionBannerHost.isHidden, "選択バナーが閉じる")
    XCTAssertEqual(stack.view.frame, pane.bodyRect, "SurfaceStack の枠が本体全体へ戻る")
    XCTAssertEqual(
      pane.shell.bodyBandHeight, Theme.Layout.editorDiffHeader,
      "bodyBandHeight が見出し高さへ戻る")
    XCTAssertEqual(stack.verticalPosition, beforeScrollY, accuracy: 1.0, "スクロール補正が元に戻る")

    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(diff.hasBeenShown)
  }
}
