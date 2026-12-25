import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffStageTests {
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
    XCTAssertFalse(fixture.pane.selectionBannerHost.acceptsFirstResponder, "選択バナーは非フォーカス")
    XCTAssertEqual(fixture.pane.selectionBanner.bucket, .unstaged)
    XCTAssertEqual(fixture.pane.selectionBanner.count, 1)
    XCTAssertEqual(
      fixture.pane.selectionBannerHost.frame.height, Theme.Layout.editorDiffSelectionBanner)
    XCTAssertEqual(
      stack.view.frame.minY, fixture.pane.bodyRect.minY + Theme.Layout.editorDiffSelectionBanner,
      "SurfaceStack 上端が 32pt 押し下がる")
    XCTAssertEqual(
      stack.view.frame.height,
      fixture.pane.bodyRect.height - Theme.Layout.editorDiffSelectionBanner,
      "SurfaceStack 高さが 32pt 縮む")
    XCTAssertEqual(
      fixture.pane.shell.bodyBandHeight,
      Theme.Layout.editorDiffSelectionBanner + Theme.Layout.editorDiffHeader,
      "実消費者 shell.bodyBandHeight に選択バナー高さを加算")
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5, "scrollY == 0 ではスクロール補正しない")

    fixture.list.clearLineSelection()
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
    XCTAssertEqual(stack.view.frame, fixture.pane.bodyRect)
    XCTAssertEqual(
      fixture.pane.shell.bodyBandHeight, Theme.Layout.editorDiffHeader,
      "解除後は shell.bodyBandHeight が見出し高さへ戻る")
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5)
  }

  func testSelectionBannerCompensatesScrollWithHeaderCapAndForgetsOnSwitch() throws {
    let fixture = try makeLongScrollDiff()
    let stack = fixture.stack
    let row22ContentY = try XCTUnwrap(
      fixture.surface.contentTop(of: .document(22), group: DiffStageBucket.unstaged.rawValue))

    stack.placePosition(SIMD2(0, max(60, row22ContentY - 100)))
    stack.place.flush()
    let beforeScrollY = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0)
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(23), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "選択追加（非空→非空）では二重補正しない")
    fixture.list.clearLineSelection()
    XCTAssertEqual(stack.verticalPosition, beforeScrollY, accuracy: 1.0, "解除時は元の位置へ戻る")

    stack.placePosition(SIMD2(0, max(40, row22ContentY - 16)))
    stack.place.flush()
    let beforeNear = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    let viewYAfterNear = try XCTUnwrap(
      stack.viewY(of: .document(22), group: DiffStageBucket.unstaged.rawValue, in: fixture.surface))
    XCTAssertGreaterThanOrEqual(
      viewYAfterNear, Theme.Layout.editorDiffHeader - 0.5, "補正後もクリック行が見出し裏に潜らない")
    XCTAssertGreaterThan(stack.verticalPosition, beforeNear, "見出しに余裕がある分だけは補正する")
    XCTAssertLessThan(
      stack.verticalPosition - beforeNear, Theme.Layout.editorDiffSelectionBanner,
      "32pt まるごと引かずに上限で抑える")
    fixture.list.clearLineSelection()

    stack.placePosition(SIMD2(0, max(40, row22ContentY + 6)))
    stack.place.flush()
    let beforeAtHeader = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(stack.verticalPosition, beforeAtHeader, accuracy: 0.5, "見出し上では逆スクロールしない")
    XCTAssertEqual(fixture.list.selectionScroll, 0)
    fixture.list.clearLineSelection()

    stack.placePosition(SIMD2(0, max(60, row22ContentY - 100)))
    stack.place.flush()
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      fixture.list.selectionScroll, Theme.Layout.editorDiffSelectionBanner,
      "前提: +32pt 補正が記憶されている")
    try repo.write("b.txt", "b1\nb2\n")
    let otherDiff = try fixture.tab.group.editor.openDiff(key("b.txt", .workingTree))
    pumpMain(until: { otherDiff.isCaughtUp }, "別差分")
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
    XCTAssertNil(fixture.pane.diffList?.lineSelection)
    XCTAssertNil(fixture.list.selectionScroll, "離れた並びは補正を忘れる")
    XCTAssertNil(fixture.pane.diffList?.selectionScroll, "次の並びは前の並びの補正を引き継がない")
  }

  func testLeavingForAnotherScreenDuringLineSelectionKeepsThePositionBeforeTheBanner() throws {
    let fixture = try makeLongScrollDiff()
    let stack = fixture.stack
    let row22ContentY = try XCTUnwrap(
      fixture.surface.contentTop(of: .document(22), group: DiffStageBucket.unstaged.rawValue))
    stack.placePosition(SIMD2(0, max(60, row22ContentY - 100)))
    stack.place.flush()
    leaveForFilesAndReturn(fixture)
    let before = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, before + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "前提: バナーの分の補正が掛かる")

    leaveForFilesAndReturn(fixture)
    XCTAssertIdentical(fixture.pane.diffList, fixture.list, "前提: 保持していた並びへ戻る")
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
    XCTAssertEqual(stack.view.frame, fixture.pane.bodyRect, "バナーの無い枠に置く")
    XCTAssertEqual(stack.verticalPosition, before, accuracy: 1.0, "バナーが出る前の位置に戻る")
  }

  private func leaveForFilesAndReturn(_ fixture: LongScrollDiffFixture) {
    fixture.tab.group.editor.selectScreen(.files)
    fixture.pane.layoutSubtreeIfNeeded()
    fixture.tab.group.editor.selectScreen(.changes)
    fixture.pane.layoutSubtreeIfNeeded()
    fixture.stack.place.flush()
  }

  private struct LongScrollDiffFixture {
    let tab: WorkspaceTab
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
    for i in [2, 20, 21, 22, 23, 24, 118] { changed[i] = "CHANGED \(i)" }
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.applied?.plan != nil }, "diff 準備")
    diff.openFolds(diff.folding.placed.map(\.old))
    pane.layoutSubtreeIfNeeded()
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    return LongScrollDiffFixture(
      tab: tab, pane: pane, diff: diff, list: list, stack: stack, surface: surface)
  }
}
