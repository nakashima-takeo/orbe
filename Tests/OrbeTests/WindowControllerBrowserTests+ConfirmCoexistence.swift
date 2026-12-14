import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 下層エディターの `EditorConfirm` と Z=2 ブラウザ層・透かし・`⌘B` 開閉の共存契約を守る。
///
/// 壊れると何が起きるか。下層エディターに `EditorConfirm` が出ている状態で Z=2 右シートの左端をダブルクリックしても
/// 全面化できない、またはブラウザ／エディター透かし上の連打が背後の `EditorConfirm` に奪われる。
/// 確認表示中に `⌘B` で右シートを開いても確認が閉じない、逆に非焦点の右シートを `⌘B` で閉じただけで
/// 下層作業中の `EditorConfirm`・`EditorPopup`・検索欄の焦点が奪われて強制閉鎖される。
extension WindowControllerBrowserTests {
  private static let confirmContent = EditorConfirmContent(
    title: "a.txt の変更を破棄しますか？", message: "この操作は元に戻せません。", confirmTitle: "破棄",
    label: "変更を破棄")

  /// `EditorConfirm` 表示中でも、Z=2 右シート左端ダブルクリック全面化およびブラウザ／エディター透かし上の
  /// 連打は背後の `EditorConfirmHost` に奪われず、確認ダイアログ自身の領域上の連打のみ遮断される。
  @MainActor
  func testEditorConfirmDropsOnlyItsOwnRepeatedPressAndAllowsBrowserResizeAndPeekDoubleClicks()
    throws
  {
    let window = BorderlessMouseTrackingWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 960, height: 600)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let wc = try restore(
      [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain])],
      window: window)
    let option = OptionHoldDriver(wc)
    window.isKey = true
    placeOffscreen(window)

    let tab = try XCTUnwrap(wc.activeTab)
    let pane = tab.group.view.editor
    _ = try tab.group.editor.open(try caseFile("confirm-z2.txt", "body"), as: .pinned)
    wc.toggleEditorFace()
    wc.setBrowserMode(.sheet, animated: false)
    wc.browserView.setSheetRatio(0.50)
    layout(wc)

    // 1. 対の前提: 確認ダイアログが最前面の左半面領域では clickCount == 2 を確実に遮断する。
    pane.confirm.show(Self.confirmContent) {}
    XCTAssertTrue(pane.confirm.isShown)
    let confirmOnlyPoint = pane.convert(NSPoint(x: 80, y: 200), to: nil)
    window.receivedLeftMouseDownCounts.removeAll()
    deliverClick(at: confirmOnlyPoint, in: window, clickCount: 2)
    XCTAssertEqual(
      window.receivedLeftMouseDownCounts, [],
      "確認が最前面にある座標の連打は EditorConfirmHost が遮断する")

    // 2. ブラウザ透かし中（Z=2 最前面が BrowserLayerView）: 確認と重なる座標の連打を奪わない。
    option.hold()
    XCTAssertTrue(wc.browserPeeking)
    window.receivedLeftMouseDownCounts.removeAll()
    deliverClick(at: confirmOnlyPoint, in: window, clickCount: 2)
    XCTAssertEqual(
      window.receivedLeftMouseDownCounts, [2],
      "ブラウザ透かし上の連打は背後の EditorConfirmHost に奪われない")
    option.send([])

    assertConfirmAllowsResizeDoubleClickAndEditorPeek(
      wc: wc, tab: tab, window: window, option: option, point: confirmOnlyPoint)
  }

  @MainActor
  private func assertConfirmAllowsResizeDoubleClickAndEditorPeek(
    wc: WindowController, tab: WorkspaceTab,
    window: BorderlessMouseTrackingWindow, option: OptionHoldDriver, point: NSPoint
  ) {
    let pane = tab.group.view.editor
    // 3. Z=2 右シート左端ダブルクリック全面化: 確認表示中でも resizeHandle への連打を奪わず全面化する。
    //    AppKit は 1 回目押下を経た連打として clickCount == 2 を mouseDown へ配るため、
    //    1 回目押下後に確認を表示し、pressMonitor 有効下の clickCount == 2 で全面化を検証する。
    let handle = wc.browserView.resizeHandle
    let handlePoint = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
    XCTAssertTrue(window.contentView?.hitTest(handlePoint) === handle, "前提: 左端座標は resizeHandle")
    deliverClick(at: handlePoint, in: window, clickCount: 1)
    pane.confirm.show(Self.confirmContent) {}
    XCTAssertTrue(pane.confirm.isShown, "前提: 連打 2 回目送出時点で確認が表示中で pressMonitor が有効")
    window.receivedLeftMouseDownCounts.removeAll()
    deliverClick(at: handlePoint, in: window, clickCount: 2)
    XCTAssertEqual(
      window.receivedLeftMouseDownCounts, [2],
      "Z=2 右シート左端の連打は背後の EditorConfirmHost に奪われない")
    XCTAssertEqual(wc.browserMode, .full, "確認表示中でも Z=2 左端ダブルクリックで全面化する")
    nextTurn()
    XCTAssertFalse(pane.confirm.isShown, "全面化に伴う焦点移動で確認はキャンセル閉鎖される")

    // 4. エディター透かし中（GroupFacesView が最前面）: 確認と重なる座標の連打を奪わない。
    wc.setBrowserMode(.closed, animated: false)
    pane.confirm.show(Self.confirmContent) {}
    option.hold()
    XCTAssertEqual(tab.group.view.mode, .peek, "前提: エディターを透かし中")
    XCTAssertTrue(pane.confirm.isShown, "前提: 透かし中も確認は閉じず維持")
    window.receivedLeftMouseDownCounts.removeAll()
    deliverClick(at: point, in: window, clickCount: 2)
    XCTAssertEqual(
      window.receivedLeftMouseDownCounts, [2],
      "エディター透かし上の連打は背後の EditorConfirmHost に奪われない")
    option.send([])
    pane.confirm.close(.escape)
  }

  /// `⌘B` は閉→開ではブラウザへ焦点を移して下層 `EditorConfirm` をキャンセル閉鎖する一方、
  /// 非焦点右シートの開→閉では下層作業中の `EditorConfirm`・`EditorPopup`・検索欄の焦点を維持する。
  /// ブラウザ焦点中または下層外落下からの `⌘B` 閉鎖は従来どおり下層へ焦点を復帰する。
  @MainActor
  func testCommandBClosesConfirmOnOpenButPreservesUnderlayConfirmPopupAndSearchOnUnfocusedClose()
    throws
  {
    let window = OrbeWindowFake()
    let wc = try restore(
      [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain])],
      window: window)
    window.isKey = true
    let tab = try XCTUnwrap(wc.activeTab)
    let pane = tab.group.view.editor
    let doc = try tab.group.editor.open(try caseFile("cmdb-confirm.txt", "hello"), as: .pinned)
    wc.toggleEditorFace()

    // 1. ブラウザ閉→開の ⌘B: ブラウザへ焦点が移り、下層 EditorConfirm は確定せずキャンセル閉鎖される。
    var confirmed = 0
    pane.confirm.show(Self.confirmContent) { confirmed += 1 }
    XCTAssertTrue(pane.confirm.isShown)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")))
    nextTurn()
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertTrue(wc.browserView.focusIsInside, "開いた右シートへ焦点が移る")
    XCTAssertFalse(pane.confirm.isShown, "右シート開放による焦点移動で EditorConfirm がキャンセル閉鎖される")
    XCTAssertEqual(confirmed, 0)

    // 2. 非焦点右シート開→閉の ⌘B（下層 EditorConfirm 焦点中）: 確認と焦点を維持する。
    pane.confirm.show(Self.confirmContent) { confirmed += 1 }
    XCTAssertTrue(pane.focusIsInConfirm)
    XCTAssertFalse(wc.browserView.focusIsInside)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")))
    nextTurn()
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(pane.confirm.isShown, "非焦点右シート閉鎖で下層 EditorConfirm を強制閉鎖しない")
    XCTAssertTrue(pane.focusIsInConfirm, "EditorConfirm の焦点を維持する")
    XCTAssertEqual(confirmed, 0)
    pane.confirm.close(.escape)

    try assertUnfocusedSheetClosePreservesPopupSearchAndFocusedCloseRestoresBody(
      wc: wc, pane: pane, doc: doc, window: window)
  }

  @MainActor
  private func assertUnfocusedSheetClosePreservesPopupSearchAndFocusedCloseRestoresBody(
    wc: WindowController, pane: EditorPaneView, doc: EditorDocument, window: OrbeWindowFake
  ) throws {
    // 3. 非焦点右シート開→閉の ⌘B（下層 EditorPopup 焦点中）: ポップアップと内部欄焦点を維持する。
    wc.setBrowserMode(.sheet, animated: false)
    let popupOwner = FocusablePopupOwner()
    pane.popup.open(popupOwner)
    XCTAssertTrue(pane.popup.isOpen)
    XCTAssertTrue(window.firstResponder === popupOwner.field)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")))
    nextTurn()
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(pane.popup.isOpen, "非焦点右シート閉鎖で下層 EditorPopup を強制閉鎖しない")
    XCTAssertTrue(window.firstResponder === popupOwner.field, "EditorPopup 内の欄焦点を維持する")
    pane.popup.close(.escape)

    // 4. 非焦点右シート開→閉の ⌘B（下層エディター検索欄焦点中）: 検索欄焦点を維持する。
    wc.setBrowserMode(.sheet, animated: false)
    pane.showSearch()
    let searchEditor = try waitEditor(in: pane, window: window, "下層エディター検索欄に焦点")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")))
    nextTurn()
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(window.firstResponder === searchEditor, "非焦点右シート閉鎖で検索欄の焦点を維持する")

    // 5. 対照: ブラウザ焦点中の右シート ⌘B 閉鎖、および下層外落下からの閉鎖は下層本文へ復帰する。
    wc.setBrowserMode(.sheet, animated: false)
    XCTAssertTrue(wc.browserView.focusIsInside)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")))
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(
      window.firstResponder === doc.surface.placeView, "ブラウザ焦点中の右シート閉鎖は下層本文へ復帰する")

    wc.setBrowserMode(.sheet, animated: false)
    window.makeFirstResponder(nil)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("b")))
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(
      window.firstResponder === doc.surface.placeView, "下層外へ焦点落下していた閉鎖は下層本文へ復帰する")
  }
}

/// `NSApp.sendEvent` からローカルモニタを通過して窓へ到達した `leftMouseDown` の clickCount を記録する borderless 窓。
private final class BorderlessMouseTrackingWindow: OrbeWindowFake {
  var receivedLeftMouseDownCounts: [Int] = []

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown {
      receivedLeftMouseDownCounts.append(event.clickCount)
    }
    super.sendEvent(event)
  }
}

@MainActor
private final class FocusablePopupOwner: EditorPopupOwner {
  final class Field: NSView {
    override var acceptsFirstResponder: Bool { true }
  }
  let field = Field()

  func popupContent() -> AnyView {
    AnyView(
      EditorPopupGround {
        FocusableViewRepresentable(view: self.field).frame(width: 120, height: 24)
      })
  }
  func popupDidOpen() { field.window?.makeFirstResponder(field) }
  func popupWillClose(_ dismissal: EditorDismissal) {}
  func popupKeyEquivalent(_ event: NSEvent) -> Bool { false }
}

private struct FocusableViewRepresentable: NSViewRepresentable {
  let view: NSView
  func makeNSView(context: Context) -> NSView { view }
  func updateNSView(_ nsView: NSView, context: Context) {}
}
