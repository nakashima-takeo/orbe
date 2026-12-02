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
  /// 7 段階の優先順位と、JS ダイアログ提示可否（下層対話文脈が `.page` のときのみ許可）を守る。
  func testPriorityResolutionAndJSDialogPresentationGate() {
    let resolve = BrowserInteractionContext.resolve
    var s = BrowserInteractionContext.Snapshot(
      hasActiveJSDialog: true, popoverState: .profile, isSidebarOverlay: true,
      isEditingToolbarURL: true, isEditingFind: true, isEditingConsoleEval: true,
      isEditingNewTabURL: true, isShowingHandoffCard: true)
    XCTAssertEqual(resolve(s), .jsDialog)
    XCTAssertFalse(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    s.hasActiveJSDialog = false
    XCTAssertEqual(resolve(s), .formPopover)
    XCTAssertFalse(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    s.popoverState = .moreMenu
    XCTAssertEqual(resolve(s), .utilityPopover(.moreMenu, pageAvailability: .urlOnly))
    XCTAssertFalse(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    s.popoverState = .downloads
    XCTAssertEqual(resolve(s), .utilityPopover(.downloads, pageAvailability: .urlOnly))

    s.popoverState = nil
    XCTAssertEqual(resolve(s), .sidebarOverlay(editingToolbarURL: true, pageAvailability: .urlOnly))
    XCTAssertFalse(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    s.isSidebarOverlay = false
    XCTAssertEqual(resolve(s), .chromeTextInput(.toolbarURL, pageAvailability: .urlOnly))
    XCTAssertFalse(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    s.isEditingToolbarURL = false
    XCTAssertEqual(resolve(s), .chromeTextInput(.find, pageAvailability: .urlOnly))
    s.isEditingFind = false
    XCTAssertEqual(resolve(s), .chromeTextInput(.consoleEval, pageAvailability: .urlOnly))
    s.isEditingConsoleEval = false
    XCTAssertEqual(resolve(s), .chromeTextInput(.newTab, pageAvailability: .urlOnly))
    s.isEditingNewTabURL = false
    XCTAssertEqual(resolve(s), .handoffCard)
    XCTAssertFalse(BrowserInteractionContext.allowsJSDialogPresentation(in: s))
    s.isShowingHandoffCard = false
    XCTAssertEqual(resolve(s), .page)
    XCTAssertTrue(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    // 既存 JS ダイアログ提示中でも下層が .page なら同一タブの 2 件目キュー積みを許可する。
    s.hasActiveJSDialog = true
    XCTAssertEqual(resolve(s), .jsDialog)
    XCTAssertTrue(BrowserInteractionContext.allowsJSDialogPresentation(in: s))

    // 既存 JS ダイアログ提示中でも下層にいずれか 1 つでも遮蔽文脈があれば提示を拒否する。
    let occludingSnapshots: [(String, BrowserInteractionContext.Snapshot)] = [
      ("formPopover", .init(hasActiveJSDialog: true, popoverState: .profile)),
      ("utilityPopover", .init(hasActiveJSDialog: true, popoverState: .moreMenu)),
      ("sidebarOverlay", .init(hasActiveJSDialog: true, isSidebarOverlay: true)),
      ("toolbarURL", .init(hasActiveJSDialog: true, isEditingToolbarURL: true)),
      ("find", .init(hasActiveJSDialog: true, isEditingFind: true)),
      ("consoleEval", .init(hasActiveJSDialog: true, isEditingConsoleEval: true)),
      ("newTab", .init(hasActiveJSDialog: true, isEditingNewTabURL: true)),
      ("handoffCard", .init(hasActiveJSDialog: true, isShowingHandoffCard: true)),
    ]
    for (label, occluded) in occludingSnapshots {
      XCTAssertEqual(resolve(occluded), .jsDialog, label)
      XCTAssertFalse(
        BrowserInteractionContext.allowsJSDialogPresentation(in: occluded),
        "hasActiveJSDialog 中でも下層に \(label) がある場合は提示を拒否する")
    }
  }

  /// 案内カード表示中（`.urlOnly`）ではページ必須 6 キーを構造的に `.consume` とし、URL 依存・ブラウザ操作は維持する。
  func testHandoffCardSuppressesPageOnlyShortcutsAcrossLayeredContexts() {
    let pageOnly: [BrowserKeyAction] = [.zoomIn, .zoomOut, .resetZoom, .find, .printPage, .reload]
    let handoffContexts: [BrowserInteractionContext] = [
      .handoffCard,
      .utilityPopover(.moreMenu, pageAvailability: .urlOnly),
      .utilityPopover(.downloads, pageAvailability: .urlOnly),
      .sidebarOverlay(editingToolbarURL: false, pageAvailability: .urlOnly),
      .sidebarOverlay(editingToolbarURL: true, pageAvailability: .urlOnly),
      .chromeTextInput(.toolbarURL, pageAvailability: .urlOnly),
      .chromeTextInput(.consoleEval, pageAvailability: .urlOnly),
    ]
    for ctx in handoffContexts {
      for action in pageOnly {
        XCTAssertEqual(
          ctx.disposition(for: action), .consume,
          "\(ctx) では \(action) を構造的に .consume とする")
      }
    }

    // URL 依存・ブラウザ系は案内カード上で有効。
    XCTAssertEqual(BrowserInteractionContext.handoffCard.disposition(for: .copyCleanURL), .execute)
    XCTAssertEqual(BrowserInteractionContext.handoffCard.disposition(for: .openExternal), .execute)
    XCTAssertEqual(
      BrowserInteractionContext.handoffCard.disposition(for: .focusAddressBar), .execute)
    XCTAssertEqual(
      BrowserInteractionContext.utilityPopover(.moreMenu, pageAvailability: .urlOnly)
        .disposition(for: .openExternal),
      .closePopoverAndExecute)
    XCTAssertEqual(
      BrowserInteractionContext.utilityPopover(.downloads, pageAvailability: .urlOnly)
        .disposition(for: .toggleDownloads),
      .toggleClosePopover)
    XCTAssertEqual(
      BrowserInteractionContext.handoffCard.focusTarget(hasNavigatedWebView: true), .selfLayer)
    XCTAssertEqual(
      BrowserInteractionContext.handoffCard.containmentBoundary(hasNavigatedWebView: true),
      .selfLayer)
    XCTAssertEqual(
      BrowserInteractionContext.handoffCard.disposition(
        for: .showSettings, isArrowTabSwitch: false, isTextEditorInModal: false),
      .forward)
    XCTAssertEqual(
      BrowserInteractionContext.chromeTextInput(.toolbarURL, pageAvailability: .urlOnly)
        .focusTarget(hasNavigatedWebView: true),
      .selfLayer)
    XCTAssertEqual(
      BrowserInteractionContext.chromeTextInput(.toolbarURL, pageAvailability: .urlOnly)
        .disposition(for: .openExternal),
      .consume)
    XCTAssertEqual(
      BrowserInteractionContext.chromeTextInput(.toolbarURL, pageAvailability: .urlOnly)
        .disposition(for: .focusAddressBar),
      .execute)
  }

  /// 未遷移タブ（`.none`）上のユーティリティポップオーバーはページ必須 6 キー＋URL 必須 2 キーの計 8 キーを `.consume` 統一する。
  func testEmptyTabUtilityPopoverConsumesPageAndURLShortcuts() {
    let unsupported: [BrowserKeyAction] = [
      .zoomIn, .zoomOut, .resetZoom, .find, .printPage, .reload, .copyCleanURL, .openExternal,
    ]
    for kind in [BrowserUtilityPopoverKind.moreMenu, .downloads] {
      let ctx = BrowserInteractionContext.utilityPopover(kind, pageAvailability: .none)
      for action in unsupported {
        XCTAssertEqual(
          ctx.disposition(for: action), .consume,
          "未遷移タブ上の \(kind) では \(action) を維持消費する")
      }
      XCTAssertEqual(
        ctx.disposition(for: .focusAddressBar), .closePopoverAndExecute,
        "未遷移タブ上でもブラウザ操作 ⌘L は閉じて実行する")
    }
    XCTAssertEqual(
      BrowserInteractionContext.utilityPopover(.downloads, pageAvailability: .none)
        .disposition(for: .toggleDownloads),
      .toggleClosePopover)

    // resolve 経由でも pageAvailability: .none がユーティリティポップオーバー・狭幅オーバーレイ・入力欄へ伝播する。
    XCTAssertEqual(
      BrowserInteractionContext.resolve(
        .init(popoverState: .moreMenu, pageAvailability: .none)),
      .utilityPopover(.moreMenu, pageAvailability: .none))
    XCTAssertEqual(
      BrowserInteractionContext.resolve(
        .init(isSidebarOverlay: true, pageAvailability: .none)),
      .sidebarOverlay(editingToolbarURL: false, pageAvailability: .none))
    for action in unsupported {
      XCTAssertEqual(
        BrowserInteractionContext.sidebarOverlay(editingToolbarURL: false, pageAvailability: .none)
          .disposition(for: action),
        .consume)
    }
  }

  /// `allowsContentStageFocus` と `allowsChromeInputFocus(_:)` が上位文脈と狭幅オーバーレイ URL 編集の境界を守る。
  func testContentStageAndChromeInputFocusCapabilities() {
    XCTAssertTrue(BrowserInteractionContext.page.allowsContentStageFocus)
    XCTAssertTrue(BrowserInteractionContext.handoffCard.allowsContentStageFocus)
    for blocked: BrowserInteractionContext in [
      .jsDialog, .formPopover, .utilityPopover(.moreMenu),
      .sidebarOverlay(editingToolbarURL: false), .chromeTextInput(.toolbarURL),
    ] {
      XCTAssertFalse(blocked.allowsContentStageFocus, "\(blocked) では本文ステージ焦点不可")
    }

    let overlayEditing = BrowserInteractionContext.sidebarOverlay(editingToolbarURL: true)
    XCTAssertTrue(overlayEditing.allowsChromeInputFocus(.toolbarURL))
    for other: BrowserChromeTextInputKind in [.newTab, .find, .consoleEval] {
      XCTAssertFalse(overlayEditing.allowsChromeInputFocus(other))
    }
    XCTAssertFalse(
      BrowserInteractionContext.sidebarOverlay(editingToolbarURL: false)
        .allowsChromeInputFocus(.toolbarURL))
    XCTAssertTrue(BrowserInteractionContext.chromeTextInput(.find).allowsChromeInputFocus(.find))
    XCTAssertFalse(
      BrowserInteractionContext.chromeTextInput(.find).allowsChromeInputFocus(.toolbarURL))
    for modal: BrowserInteractionContext in [.jsDialog, .formPopover, .utilityPopover(.downloads)] {
      XCTAssertFalse(modal.allowsChromeInputFocus(.toolbarURL))
      XCTAssertFalse(modal.allowsChromeInputFocus(.find))
    }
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
      more.disposition(for: .showSettings, isArrowTabSwitch: false, isTextEditorInModal: false),
      .closePopoverAndForward)

    let downloads = BrowserInteractionContext.utilityPopover(.downloads)
    XCTAssertEqual(downloads.disposition(for: .toggleDownloads), .toggleClosePopover)
    XCTAssertEqual(downloads.disposition(for: .zoomIn), .closePopoverAndExecute)
    XCTAssertEqual(
      downloads.disposition(for: .nextTab, isArrowTabSwitch: true, isTextEditorInModal: false),
      .closePopoverAndForward)

    // 2. フォームポップオーバーと JS ダイアログ: ブラウザ操作は無動作消費、モーダル内テキスト入力中の ⌘⇧←/→ のみ素通し。
    XCTAssertEqual(BrowserInteractionContext.jsDialog.disposition(for: .zoomIn), .consume)
    XCTAssertEqual(
      BrowserInteractionContext.formPopover.disposition(for: .toggleDownloads), .consume)
    for modal in [BrowserInteractionContext.jsDialog, .formPopover] {
      XCTAssertEqual(
        modal.disposition(for: .nextTab, isArrowTabSwitch: true, isTextEditorInModal: true),
        .passthroughToTextEditor)
      XCTAssertEqual(
        modal.disposition(for: .nextTab, isArrowTabSwitch: true, isTextEditorInModal: false),
        .consume)
      XCTAssertEqual(
        modal.disposition(for: .nextTab, isArrowTabSwitch: false, isTextEditorInModal: true),
        .consume)
      XCTAssertEqual(
        modal.disposition(for: .showSettings, isArrowTabSwitch: false, isTextEditorInModal: true),
        .consume)
    }

    // 3. クローム入力 4 種: Find/Console 評価のみズーム許可、URL/新タブはズーム抑止。4 種とも ⌘R/P/⇧C/⇧O は抑止。
    //    上位 WindowCommand は ⌘⇧←/→ のみ素通し、文字編集と衝突しない上位コマンドは転送（toolbarURL は編集終了付き）。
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

  /// クローム内テキスト入力欄 4 種と狭幅オーバーレイ URL 編集中では、`⌘⇧←` / `⌘⇧→` を素通し保護しつつ
  /// 文字編集と衝突しない上位 `WindowCommand` を転送する（URL 編集中は編集終了を伴う）。
  func testChromeTextInputWindowCommandDispositions() {
    for input in [
      BrowserChromeTextInputKind.toolbarURL, .newTab, .find, .consoleEval,
    ] {
      let ctx = BrowserInteractionContext.chromeTextInput(input)
      XCTAssertEqual(
        ctx.disposition(for: .nextTab, isArrowTabSwitch: true, isTextEditorInModal: false),
        .passthroughToTextEditor)
      XCTAssertEqual(
        ctx.disposition(for: .showSettings, isArrowTabSwitch: false, isTextEditorInModal: false),
        input == .toolbarURL ? .endURLEditingAndForward : .forward)
    }
    XCTAssertEqual(
      BrowserInteractionContext.sidebarOverlay(editingToolbarURL: true)
        .disposition(for: .toggleEditorFace, isArrowTabSwitch: false, isTextEditorInModal: false),
      .endURLEditingAndForward)
    XCTAssertEqual(
      BrowserInteractionContext.sidebarOverlay(editingToolbarURL: true)
        .disposition(for: .prevTab, isArrowTabSwitch: true, isTextEditorInModal: false),
      .passthroughToTextEditor)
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
