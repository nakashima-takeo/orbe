import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class EditorConfirmTests: OrbeTestCase {
  struct Hosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    let document: EditorDocument
    @MainActor var confirm: EditorConfirm { pane.confirm }
  }

  private let content = EditorConfirmContent(
    title: "a.txt の変更を破棄しますか？", message: "この操作は元に戻せません。", confirmTitle: "破棄",
    label: "変更を破棄")
  private var confirmed = 0

  private func host() throws -> Hosted {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = hostEditor(tab, width: 900, height: 600)
    let document = try tab.group.editor.open(try caseFile("a.txt", "a"), as: .pinned)
    window.makeFirstResponder(document.surface.placeView)
    return Hosted(tab: tab, pane: tab.group.view.editor, window: window, document: document)
  }

  private func show(_ hosted: Hosted) {
    hosted.confirm.show(content) { [weak self] in self?.confirmed += 1 }
    XCTAssertTrue(hosted.pane.focusIsInConfirm, "前提: 確認がフォーカスを持つ")
  }

  func testWhileShownEveryPressOnTheFaceGoesToTheConfirmAndAfterClosingItReachesTheFace() throws {
    let hosted = try host()
    let pane = hosted.pane
    func hit(_ point: NSPoint) -> NSView? { pane.hitTest(pane.convert(point, to: pane.superview)) }
    let points = [
      NSPoint(x: pane.bounds.maxX - 20, y: pane.isFlipped ? 10 : pane.bounds.maxY - 10),
      NSPoint(x: 20, y: pane.bounds.midY),
      NSPoint(x: pane.bounds.midX, y: pane.bounds.midY),
    ]

    show(hosted)
    for point in points {
      XCTAssertTrue(hit(point)?.isDescendant(of: pane.confirmHost) == true, "\(point) は確認が受ける")
    }
    hosted.confirm.close(.escape)
    for point in points {
      XCTAssertFalse(hit(point)?.isDescendant(of: pane.confirmHost) ?? true, "閉じた後の \(point) は面へ届く")
    }
  }

  private func buttonPoints(_ hosted: Hosted) -> (cancel: NSPoint, confirm: NSPoint) {
    let pane = hosted.pane
    pane.layoutSubtreeIfNeeded()
    let dialog = NSHostingView(
      rootView: EditorConfirmDialog(content: content, cancel: {}, confirm: {})
        .frame(width: Theme.Layout.editorConfirmWidth)
        .environment(\.localization, pane.localization))
    let confirmButton = NSHostingView(
      rootView: EditorLargeButton(title: content.confirmTitle, ground: .danger, action: {}))
    let buttonsRight =
      pane.bounds.midX + Theme.Layout.editorConfirmWidth / 2
      - Theme.Layout.editorConfirmPadX
    let cancelRight =
      buttonsRight - confirmButton.fittingSize.width - Theme.Layout.editorConfirmButtonGap
    let fromTop =
      Theme.Layout.editorConfirmTop + dialog.fittingSize.height
      - Theme.Layout.editorConfirmPadBottom
      - Theme.Layout.editorLargeButton / 2
    let y = pane.isFlipped ? fromTop : pane.bounds.maxY - fromTop
    return (NSPoint(x: cancelRight - 6, y: y), NSPoint(x: buttonsRight - 6, y: y))
  }

  func testOnlyTheConfirmButtonConfirmsAndTheCancelButtonAndTheVeilDoNot() throws {
    let hosted = try host()
    let pane = hosted.pane
    placeOffscreen(hosted.window)
    show(hosted)
    let buttons = buttonPoints(hosted)
    func press(_ point: NSPoint) throws {
      try click(pane, at: point)
      flush(hosted.window)
    }

    try press(NSPoint(x: 20, y: pane.isFlipped ? 20 : pane.bounds.maxY - 20))
    XCTAssertTrue(hosted.confirm.isShown, "幕の押下では閉じない")
    try press(buttons.cancel)
    XCTAssertFalse(hosted.confirm.isShown, "「キャンセル」で閉じる")
    XCTAssertEqual(confirmed, 0, "幕と「キャンセル」では確定しない")

    show(hosted)
    try press(buttons.confirm)
    XCTAssertFalse(hosted.confirm.isShown)
    XCTAssertEqual(confirmed, 1, "「破棄」で確定する")
  }

  func testARepeatedPressDoesNotConfirmAndReachesTheFaceAfterClosing() throws {
    let hosted = try host()
    let pane = hosted.pane
    let recorder = PressRecorder(frame: NSRect(x: 100, y: 100, width: 200, height: 100))
    hosted.tab.group.view.addSubview(recorder)
    placeOffscreen(hosted.window)
    show(hosted)
    let buttons = buttonPoints(hosted)

    try click(pane, at: buttons.confirm, count: 2)
    flush(hosted.window)
    XCTAssertTrue(hosted.confirm.isShown, "連打の 2 回目では閉じない")
    XCTAssertEqual(confirmed, 0, "連打の 2 回目では確定しない")
    try click(pane, at: buttons.confirm)
    flush(hosted.window)
    XCTAssertEqual(confirmed, 1, "1 回目の押下で確定する")

    try click(recorder, at: NSPoint(x: 100, y: 50))
    try click(recorder, at: NSPoint(x: 100, y: 50), count: 2)
    XCTAssertEqual(recorder.clickCounts, [1, 2], "閉じた後は、面の上の連打の押下が届く")
  }

  func testWhileShownARepeatedPressOnAFrontViewOrWhilePeekingIsNotDropped() throws {
    let hosted = try host()
    let pane = hosted.pane
    let window = try XCTUnwrap(hosted.window as? OrbeWindow)
    placeOffscreen(window)
    show(hosted)

    let point = NSPoint(x: pane.bounds.midX, y: pane.bounds.midY)
    let windowPoint = pane.convert(point, to: nil)
    var windowCounts: [Int] = []
    window.onWillLeftMouseDown = { event in
      windowCounts.append(event.clickCount)
      return nil
    }

    try click(pane, at: point, count: 2)
    XCTAssertEqual(windowCounts, [], "前提: 確認が最前面の座標では連打を遮断する")

    let overlay = PressRecorder(frame: hosted.tab.group.view.bounds)
    hosted.tab.group.view.addSubview(overlay)
    XCTAssertTrue(window.contentView?.hitTest(windowPoint) === overlay, "前提: 最前面ビューが hitTest を受ける")
    try click(overlay, at: NSPoint(x: overlay.bounds.midX, y: overlay.bounds.midY), count: 2)
    XCTAssertEqual(overlay.clickCounts, [2], "最前面ビュー上の連打は確認に奪われず届く")
    overlay.removeFromSuperview()

    hosted.tab.group.view.show(.peek, animated: false)
    XCTAssertTrue(hosted.confirm.isShown, "前提: 透かし中も確認は閉じず維持される")
    XCTAssertTrue(
      window.contentView?.hitTest(windowPoint) === hosted.tab.group.view,
      "前提: 透かし中は器が最前面で hitTest を受ける")
    windowCounts.removeAll()
    try click(pane, at: point, count: 2)
    XCTAssertEqual(windowCounts, [2], "透かし中の連打は確認に奪われず窓へ届く")
  }

  func testWhileShownTheEditorsCommandKeysDoNothingAndTheWindowsKeysPassOn() throws {
    let hosted = try host()
    let pane = hosted.pane
    var commands: [WindowCommand] = []
    hosted.tab.group.onWindowCommand = { commands.append($0) }
    let commandB = NSEvent.key("b")
    let before = pane.sidebar.isOpen
    XCTAssertTrue(pane.performKeyEquivalent(with: commandB))
    let toggled = pane.sidebar.isOpen
    XCTAssertNotEqual(toggled, before, "前提: 確認が無ければ ⌘B は左の列を開閉する")

    show(hosted)
    XCTAssertTrue(pane.performKeyEquivalent(with: commandB), "⌘B は消費する")
    XCTAssertEqual(pane.sidebar.isOpen, toggled, "確認の間の ⌘B は左の列を開閉しない")
    XCTAssertTrue(commands.isEmpty, "エディター所有キーは窓へ渡らない")
    XCTAssertTrue(hosted.confirm.isShown)
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("w")))
    XCTAssertEqual(commands, [.closeTab], "⌘W は窓へ渡る")
  }

  func testSwitchingScreensChangingTheRootHidingTheFaceOrTheFocusLeavingClosesWithoutConfirming()
    throws
  {
    let hosted = try host()
    let other = TestScratch.caseDir.appendingPathComponent("other")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let outsider = NSTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
    hosted.tab.group.view.addSubview(outsider)

    show(hosted)
    hosted.tab.group.editor.selectScreen(.changes)
    pumpMain(until: { !hosted.confirm.isShown }, "画面を切り替えると閉じる")

    show(hosted)
    hosted.tab.group.rekey(GitWorktreeRoot.root(of: other.path))
    pumpMain(until: { !hosted.confirm.isShown }, "cd で閉じる")

    show(hosted)
    hosted.tab.group.view.show(.tab, animated: false)
    XCTAssertFalse(hosted.confirm.isShown, "面が隠れると閉じる")

    hosted.tab.group.view.show(.editor, animated: false)
    show(hosted)
    XCTAssertTrue(hosted.window.makeFirstResponder(outsider))
    nextTurn()
    XCTAssertFalse(hosted.confirm.isShown, "フォーカスが外へ移ると閉じる")
    let responder = try XCTUnwrap(hosted.window.firstResponder as? NSView)
    XCTAssertTrue(responder === outsider || responder.isDescendant(of: outsider), "移った先に残る")

    show(hosted)
    hosted.window.contentView = nil
    XCTAssertFalse(hosted.confirm.isShown, "面が窓から外れると閉じる")
    XCTAssertEqual(confirmed, 0, "どのきっかけでも確定しない")
  }

  func testEscapeOrTheFocusFallingToTheWindowReturnsTheFocusToWhereItWas() throws {
    let hosted = try host()
    show(hosted)

    try XCTUnwrap(hosted.window.firstResponder).keyDown(with: .key("\u{1b}", []))
    XCTAssertFalse(hosted.confirm.isShown)
    XCTAssertTrue(hosted.window.firstResponder === hosted.document.surface.placeView, "esc で本体へ戻る")

    show(hosted)
    hosted.window.makeFirstResponder(nil)
    nextTurn()
    XCTAssertFalse(hosted.confirm.isShown, "窓へ落ちると閉じる")
    XCTAssertEqual(confirmed, 0)
    XCTAssertTrue(
      hosted.window.firstResponder === hosted.document.surface.placeView, "窓へ落ちても本体へ戻る")
  }

  func testPeekingHidesTheConfirmWithoutClosingIt() throws {
    let hosted = try host()
    let pane = hosted.pane
    show(hosted)

    hosted.tab.group.view.show(.peek, animated: false)
    XCTAssertTrue(hosted.confirm.isShown, "透かしでは閉じない")
    XCTAssertTrue(pane.focusIsInConfirm, "フォーカスは確認のまま")
    XCTAssertEqual(pane.confirmHost.alphaValue, 0, "透かしている間は見えない")
    hosted.tab.group.view.show(.editor, animated: false)
    XCTAssertEqual(pane.confirmHost.alphaValue, 1, "透かし終えると見える")
  }

  func testWhileShownTheFaceShowsVoiceOverOnlyTheConfirmAsAModalDialog() throws {
    let hosted = try host()
    let pane = hosted.pane
    let host = pane.confirmHost
    show(hosted)

    let children = try XCTUnwrap(pane.accessibilityChildren() as? [NSView])
    XCTAssertEqual(children.count, 1)
    XCTAssertTrue(children.first === host, "面の子は確認だけ")
    XCTAssertTrue(host.isAccessibilityElement())
    XCTAssertEqual(host.accessibilitySubrole(), .dialog)
    XCTAssertEqual(host.accessibilityLabel(), content.label)
    XCTAssertTrue(host.isAccessibilityModal())

    hosted.confirm.close(.escape)
    let after = pane.accessibilityChildren() ?? []
    XCTAssertFalse(after.isEmpty)
    XCTAssertFalse(after.contains { ($0 as? NSView) === host }, "閉じると、子は幕の裏の部品に戻る")
  }
}

private final class PressRecorder: NSView {
  private(set) var clickCounts: [Int] = []

  override func mouseDown(with event: NSEvent) { clickCounts.append(event.clickCount) }
}
