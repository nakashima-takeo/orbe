import Foundation
import XCTest

@testable import Orbe

/// ブラウザ層の単一対話文脈（`BrowserInteractionContext`）の優先順位・JS ダイアログ提示可否・
/// 焦点先・`Tab` 境界・キー裁定マトリクス、および `BrowserViewportLayout` の幅適応配置契約を守る。
///
/// 壊れると何が起きるか。JS ダイアログ待機キューが到達不能になる、ユーティリティポップオーバーと
/// フォームポップオーバーのキー保護が混ざる、URL 編集中にズームや再読込が暴発する、
/// あるいは狭幅右シートで Console ドロワーが本文を潰して領域外へはみ出す。
final class BrowserInteractionContextTests: OrbeTestCase {
  /// 6 段階の優先順位と、JS ダイアログ提示可否（`.page` と `.jsDialog` のみ許可）を守る。
  func testPriorityResolutionAndJSDialogPresentationGate() {
    var s = BrowserInteractionContext.Snapshot(
      hasActiveJSDialog: true, popoverState: .profile, isSidebarOverlay: true,
      isEditingToolbarURL: true, isEditingFind: true, isEditingConsoleEval: true,
      isEditingNewTabURL: true)
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .jsDialog)
    XCTAssertTrue(BrowserInteractionContext.resolve(s).allowsJSDialogPresentation)

    s.hasActiveJSDialog = false
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .formPopover)
    XCTAssertFalse(BrowserInteractionContext.resolve(s).allowsJSDialogPresentation)

    s.popoverState = .moreMenu
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .utilityPopover(.moreMenu))
    XCTAssertFalse(BrowserInteractionContext.resolve(s).allowsJSDialogPresentation)

    s.popoverState = .downloads
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .utilityPopover(.downloads))

    s.popoverState = nil
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .sidebarOverlay(editingToolbarURL: true))
    XCTAssertFalse(BrowserInteractionContext.resolve(s).allowsJSDialogPresentation)

    s.isSidebarOverlay = false
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .chromeTextInput(.toolbarURL))
    XCTAssertFalse(BrowserInteractionContext.resolve(s).allowsJSDialogPresentation)

    s.isEditingToolbarURL = false
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .chromeTextInput(.find))
    s.isEditingFind = false
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .chromeTextInput(.consoleEval))
    s.isEditingConsoleEval = false
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .chromeTextInput(.newTab))
    s.isEditingNewTabURL = false
    XCTAssertEqual(BrowserInteractionContext.resolve(s), .page)
    XCTAssertTrue(BrowserInteractionContext.resolve(s).allowsJSDialogPresentation)
  }

  /// フォーム vs ユーティリティポップオーバー、URL/新タブ vs Find/Console 入力のキー裁定・`Tab` 境界差を守る。
  func testActionAndWindowCommandDispositionsAndContainmentBoundaries() {
    // 1. ユーティリティポップオーバー: moreMenu のズームのみ維持実行、downloads の ⌘J のみトグル閉鎖。
    let more = BrowserInteractionContext.utilityPopover(.moreMenu)
    XCTAssertEqual(more.disposition(for: .zoomIn), .keepPopoverAndExecute)
    XCTAssertEqual(more.disposition(for: .zoomOut), .keepPopoverAndExecute)
    XCTAssertEqual(more.disposition(for: .resetZoom), .keepPopoverAndExecute)
    XCTAssertEqual(more.disposition(for: .copyCleanURL), .closePopoverAndExecute)
    XCTAssertEqual(
      more.disposition(for: .showSettings, isArrowTabSwitch: false, isTextEditorInPopover: false),
      .closePopoverAndForward)

    let downloads = BrowserInteractionContext.utilityPopover(.downloads)
    XCTAssertEqual(downloads.disposition(for: .toggleDownloads), .toggleClosePopover)
    XCTAssertEqual(downloads.disposition(for: .zoomIn), .closePopoverAndExecute)
    XCTAssertEqual(
      downloads.disposition(for: .nextTab, isArrowTabSwitch: true, isTextEditorInPopover: false),
      .closePopoverAndForward)

    // 2. フォームポップオーバーと JS ダイアログ: ブラウザ操作はすべて無動作消費。
    XCTAssertEqual(BrowserInteractionContext.jsDialog.disposition(for: .zoomIn), .consume)
    XCTAssertEqual(
      BrowserInteractionContext.formPopover.disposition(for: .toggleDownloads), .consume)
    XCTAssertEqual(
      BrowserInteractionContext.formPopover.disposition(
        for: .nextTab, isArrowTabSwitch: true, isTextEditorInPopover: true),
      .passthroughToTextEditor)
    XCTAssertEqual(
      BrowserInteractionContext.jsDialog.disposition(
        for: .nextTab, isArrowTabSwitch: true, isTextEditorInPopover: true),
      .consume)

    // 3. クローム入力 4 種: Find/Console 評価のみズーム許可、URL/新タブはズーム抑止。4 種とも ⌘R/P/⇧C/⇧O は抑止。
    for zoom in [BrowserKeyAction.zoomIn, .zoomOut, .resetZoom] {
      XCTAssertEqual(
        BrowserInteractionContext.chromeTextInput(.find).disposition(for: zoom), .execute)
      XCTAssertEqual(
        BrowserInteractionContext.chromeTextInput(.consoleEval).disposition(for: zoom), .execute)
      XCTAssertEqual(
        BrowserInteractionContext.chromeTextInput(.toolbarURL).disposition(for: zoom), .consume)
      XCTAssertEqual(
        BrowserInteractionContext.chromeTextInput(.newTab).disposition(for: zoom), .consume)
    }
    for protected in [BrowserKeyAction.reload, .printPage, .copyCleanURL, .openExternal] {
      XCTAssertEqual(
        BrowserInteractionContext.chromeTextInput(.find).disposition(for: protected), .consume)
      XCTAssertEqual(
        BrowserInteractionContext.chromeTextInput(.consoleEval).disposition(for: protected),
        .consume)
    }
    XCTAssertEqual(
      BrowserInteractionContext.chromeTextInput(.find).containmentBoundary(
        hasNavigatedWebView: true),
      .findBar)
    XCTAssertEqual(
      BrowserInteractionContext.chromeTextInput(.consoleEval).containmentBoundary(
        hasNavigatedWebView: true),
      .consoleDrawer)
    XCTAssertEqual(
      BrowserInteractionContext.jsDialog.focusTarget(hasNavigatedWebView: true), .jsDialog)
  }

  /// `BrowserViewportLayout` は 680pt 閾値で右 368pt / 下部適応を切り分け、Find 併用・狭幅・低高でも
  /// 各スロットが重ならず `stageBounds` 内へ完全に収まる。
  func testViewportLayoutThresholdClampingAndNonOverlapInvariants() {
    // 680pt ちょうど: 右側 368pt 配置＋Find 32pt 併用。
    let wide = BrowserViewportLayout.compute(
      stageBounds: NSRect(x: 0, y: 0, width: 680, height: 600),
      isFindOpen: true, isConsoleOpen: true)
    XCTAssertEqual(wide.consolePlacement, .right)
    XCTAssertEqual(wide.findBarFrame, NSRect(x: 0, y: 0, width: 680, height: 32))
    XCTAssertEqual(wide.consoleFrame, NSRect(x: 312, y: 32, width: 368, height: 568))
    XCTAssertEqual(wide.webFrame, NSRect(x: 0, y: 32, width: 312, height: 568))
    XCTAssertFalse(wide.webFrame.intersects(wide.consoleFrame))
    XCTAssertFalse(wide.findBarFrame.intersects(wide.webFrame))

    // 679pt: 下部配置へ切替（600 * 0.4 = 240pt、最小 160 / 最大 320 範囲内）。
    let narrow = BrowserViewportLayout.compute(
      stageBounds: NSRect(x: 0, y: 0, width: 679, height: 600),
      isFindOpen: false, isConsoleOpen: true)
    XCTAssertEqual(narrow.consolePlacement, .bottom)
    XCTAssertEqual(narrow.consoleFrame.height, 240)
    XCTAssertEqual(narrow.webFrame.height, 360)
    XCTAssertFalse(narrow.webFrame.intersects(narrow.consoleFrame))

    // 高高さ 1000pt の下部配置は上限 320pt でクランプ、低高 200pt は 60% = 120pt でクランプ。
    let tall = BrowserViewportLayout.compute(
      stageBounds: NSRect(x: 0, y: 0, width: 500, height: 1000),
      isFindOpen: false, isConsoleOpen: true)
    XCTAssertEqual(tall.consoleFrame.height, 320)
    let short = BrowserViewportLayout.compute(
      stageBounds: NSRect(x: 0, y: 0, width: 500, height: 200),
      isFindOpen: false, isConsoleOpen: true)
    XCTAssertEqual(short.consoleFrame.height, 120, "低高時は本文 40% を死守し 60% 上限でクランプ")
    XCTAssertEqual(short.webFrame.height, 80)

    // 面積 0 / Find のみの境界でもクラッシュせず非負寸法。
    let empty = BrowserViewportLayout.compute(
      stageBounds: NSRect(x: 0, y: 0, width: 0, height: 20),
      isFindOpen: true, isConsoleOpen: true)
    XCTAssertNil(empty.consolePlacement)
    XCTAssertEqual(empty.webFrame.height, 0)
  }
}
