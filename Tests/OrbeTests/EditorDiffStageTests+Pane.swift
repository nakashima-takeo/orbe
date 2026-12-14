import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// `EditorPaneView` の行選択バナー配置・同一取引スクロール補正・`Esc` 優先順の統合テスト。
extension EditorDiffStageTests {
  /// `scrollY == 0` での選択バナー出現は `stack.view.frame` を 32pt 押し下げ、`bodyBandHeight` に加算し、
  /// スクロール補正を 0 に抑える。
  func testSelectionBannerLayoutAndZeroScrollPosition() throws {
    let fixture = try makeLongScrollDiff()
    let stack = fixture.stack
    stack.placePosition(.zero)
    stack.place.flush()
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5)

    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(2), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertFalse(fixture.pane.selectionBannerHost.isHidden, "選択バナーが表示される")
    XCTAssertEqual(
      fixture.pane.selectionBannerHost.frame.height, Theme.Layout.editorDiffSelectionBanner)
    XCTAssertEqual(
      stack.view.frame.minY, fixture.pane.bodyRect.minY + Theme.Layout.editorDiffSelectionBanner,
      "SurfaceStack 上端が 32pt 押し下がる")
    XCTAssertEqual(
      fixture.pane.bodyBandHeight,
      Theme.Layout.editorDiffSelectionBanner + Theme.Layout.editorDiffHeader,
      "bodyBandHeight に選択バナー高さを加算")
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5, "scrollY == 0 ではスクロール補正しない")

    fixture.list.clearLineSelection()
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
    XCTAssertEqual(stack.view.frame, fixture.pane.bodyRect)
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5)
  }

  /// `scrollY > 0` での選択バナー出現・消失は同一取引内でスクロール補正し、張り付き見出し直下では上限で抑え、
  /// 別差分への切替時は補正記憶を忘れる。
  func testSelectionBannerCompensatesScrollWithHeaderCapAndForgetsOnSwitch() throws {
    let fixture = try makeLongScrollDiff()
    let stack = fixture.stack
    let row22ContentY = try XCTUnwrap(
      fixture.surface.contentTop(of: .document(22), group: DiffStageBucket.unstaged.rawValue))

    stack.placePosition(SIMD2(0, max(60, row22ContentY - 100)))
    stack.place.flush()
    let beforeScrollY = stack.verticalPosition
    XCTAssertGreaterThan(beforeScrollY, 0)

    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "十分下の行はバナー高さ 32pt ぶんスクロール補正")
    fixture.list.clearLineSelection()
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY, accuracy: 1.0, "解除時は同一一覧のため補正量だけ戻る")

    stack.placePosition(SIMD2(0, max(40, row22ContentY - 10)))
    stack.place.flush()
    let beforeNear = stack.verticalPosition
    let expectedClickY = try XCTUnwrap(
      stack.viewY(of: .document(22), group: DiffStageBucket.unstaged.rawValue, in: fixture.surface))
    let expectedApplied = min(
      Theme.Layout.editorDiffSelectionBanner,
      max(0, expectedClickY - Theme.Layout.editorDiffHeader))
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, beforeNear + expectedApplied, accuracy: 1.0,
      "張り付き見出し直下では見出し裏に潜らない上限で補正")
    XCTAssertLessThan(expectedApplied, Theme.Layout.editorDiffSelectionBanner)

    try repo.write("b.txt", "b1\nb2\n")
    let otherDiff = try fixture.tab.group.editor.openDiff(key("b.txt", .workingTree))
    pumpMain(until: { otherDiff.content == .ready && otherDiff.appliedPlan != nil }, "別差分")
    XCTAssertNil(fixture.pane.selectionScroll.applied, "別一覧・個別へ切替時に記憶を忘れる")
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
  }

  private struct LongScrollDiffFixture {
    let tab: TerminalTab
    let pane: EditorPaneView
    let diff: EditorDiff
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let surface: MetalTextSurface
  }

  private func makeLongScrollDiff() throws -> LongScrollDiffFixture {
    let lines = (0..<120).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "many"]).isSuccess)
    var changed = lines
    for i in [2, 20, 21, 22, 23, 24] { changed[i] = "CHANGED \(i)" }
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.appliedPlan != nil }, "diff 準備")
    diff.openFolds(diff.folding.placed.map(\.old))
    pane.layoutSubtreeIfNeeded()
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    return LongScrollDiffFixture(
      tab: tab, pane: pane, diff: diff, list: list, stack: stack, surface: surface)
  }

  /// `Esc` 優先順: `confirm` ＞ `popup` / `itemList` ＞ `findField` ＞ `diffList.lineSelection` を検証する。
  func testEscapePriorityOrder() throws {
    try repo.write("a.txt", "CHANGED 0\nline 1\n")
    let (tab, window) = makeTab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.appliedPlan != nil }, "diff 準備")
    let list = try XCTUnwrap(pane.diffList)
    let surface = try XCTUnwrap(diff.newSurface)
    window.makeFirstResponder(list.stack.responder)
    XCTAssertTrue(pane.focusIsInside)

    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNotNil(list.lineSelection, "前提: 変更行を選択中")

    let esc = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))

    // 1. 確認ダイアログ表示中は消費しない
    pane.confirm.show(
      EditorConfirmContent(title: "確認", message: "本文", confirmTitle: "破棄", label: "破棄"),
      confirm: {})
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "確認ダイアログ優先")
    XCTAssertNotNil(list.lineSelection)
    pane.confirm.close(.escape)

    // 2. ポップアップ表示中は消費しない
    pane.commitPopup.open()
    XCTAssertTrue(pane.popup.isOpen)
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "ポップアップ優先")
    XCTAssertNotNil(list.lineSelection)
    pane.popup.close(.escape)

    // 3. ファイル内検索欄が開いている間は消費しない
    _ = pane.findField.open()
    XCTAssertNotNil(pane.findField.model)
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "検索欄優先")
    XCTAssertNotNil(list.lineSelection)
    pane.findField.close()

    // 4. 上位がすべて閉じていれば Esc で選択を解除し swallowedRepeat を立てる
    pane.swallowedRepeat = nil
    window.makeFirstResponder(list.stack.responder)
    XCTAssertTrue(pane.handleDiffEscapeKey(esc), "行選択を Esc で解除")
    XCTAssertNil(list.lineSelection)
    XCTAssertEqual(pane.swallowedRepeat, "\u{1b}")
  }
}
