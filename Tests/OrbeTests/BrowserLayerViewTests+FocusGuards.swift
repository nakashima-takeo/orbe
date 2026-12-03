import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 統一環境条件（`canAcceptInteractiveFocus`）による遅延 `canFocus` 遮断、`openFindBar()` ガード、
/// 狭幅オーバーレイ→横並び復帰の `WKWebView` 焦点昇格、IME 変換中 `Tab`/`Shift+Tab` 消費、
/// JS ダイアログ `Return` キーリピート抑止、および未遷移タブのユーティリティポップオーバー 8 キー維持消費を守る。
extension BrowserLayerViewTests {
  /// クローム入力欄 4 種（URL・フォーム・Find・新タブ）の非同期フォーカスが、非キー化・前面オーバーレイ・
  /// めくり・下層移動で確実に遮断され、通常条件では同一時点で取得できること、および `openFindBar()` の
  /// めくり抑止・Console 評価欄退避・非焦点右シート焦点揃えを守る。
  func testDeferredChromeInputFocusBlockedByEnvironmentAndOpenFindBarGuards() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>Page</title><p>hello</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let browser = hosted.browser
    var hostOverlayOpen = false
    browser.isHostOverlayPresented = { hostOverlayOpen }
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/page"))

    // 1. 対の肯定: 通常条件で URL・フォーム・Find・新タブの 4 入力欄は同一手順で field editor を取得する。
    assertChromeInputPositiveFocus(in: hosted)

    // 2. 遅延 canFocus 遮断: 非キー・前面オーバーレイ・めくり・下層移動の 4 条件で焦点を奪わない。
    try assertDeferredFocusBlockedAcrossEnvironments(
      in: hosted, setOverlay: { hostOverlayOpen = $0 })

    // 3. openFindBar(): めくり中は抑止、Console 評価欄編集中は退避して開く、非焦点右シートからも焦点揃え。
    try assertOpenFindBarGuards(in: hosted)
  }

  private func assertChromeInputPositiveFocus(in hosted: Hosted) {
    let (window, browser) = (hosted.window, hosted.browser)
    browser.beginURLEditing()
    flush(window)
    nextTurn()
    XCTAssertTrue(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.barHost) == true,
      "対の肯定: 通常条件では URL 欄が field editor を取得する")
    browser.cancelURLEditing()

    browser.openPopover(.createSpace)
    flush(window)
    nextTurn()
    XCTAssertTrue(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.popoverHost) == true,
      "対の肯定: 通常条件ではフォーム入力欄が field editor を取得する")
    browser.closePopover()

    browser.openFindBar()
    flush(window)
    nextTurn()
    XCTAssertTrue(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.findBarHost) == true,
      "対の肯定: 通常条件では Find 入力欄が field editor を取得する")
    browser.closeFindBar(focusingBrowser: true)
  }

  private func assertDeferredFocusBlockedAcrossEnvironments(
    in hosted: Hosted, setOverlay: (Bool) -> Void
  ) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    let outsider = NSTextField(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
    hosted.underlay.addSubview(outsider)

    // 非キー化: URL 欄・フォーム・Find の focusToken を積んだ直後に window.isKey = false → 奪わない。
    browser.focusBrowser()
    browser.beginURLEditing()
    window.isKey = false
    flush(window)
    nextTurn()
    XCTAssertFalse(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.barHost) == true,
      "非キー化後は URL 欄の遅延フォーカスが発火しない")
    window.isKey = true
    browser.cancelURLEditing()

    // ホストオーバーレイ出現: Find 欄 focusToken 直後に前面オーバーレイ → 奪わない。
    browser.focusBrowser()
    browser.openFindBar()
    setOverlay(true)
    flush(window)
    nextTurn()
    XCTAssertFalse(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.findBarHost) == true,
      "前面オーバーレイ出現後は Find 欄の遅延フォーカスが発火しない")
    setOverlay(false)
    browser.closeFindBar(focusingBrowser: true)

    // めくり開始: フォーム focusToken 直後に setPeeking(true) → 奪わない。
    browser.focusBrowser()
    browser.openPopover(.createSpace)
    browser.setPeeking(true, animated: false)
    flush(window)
    nextTurn()
    XCTAssertFalse(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.popoverHost) == true,
      "めくり中はフォーム入力欄の遅延フォーカスが発火しない")
    browser.setPeeking(false, animated: false)
    browser.closePopover()

    // 下層移動: 新タブ入力欄の focusToken 直後に下層 outsider へ移動 → 下層から奪い返さない。
    _ = try XCTUnwrap(browser.session.openTab(url: nil, activate: true))
    browser.focusBrowser()
    browser.newTabModel.focusToken &+= 1
    XCTAssertTrue(window.makeFirstResponder(outsider))
    let outsiderEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
    flush(window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === outsiderEditor,
      "下層移動後は新タブ入力欄の遅延フォーカスが下層から焦点を奪わない")
  }

  private func assertOpenFindBarGuards(in hosted: Hosted) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    let server = try LocalLoopbackHTTPServer(routes: ["/f": "<title>F</title><p>find-me</p>"])
    defer { server.stop() }
    loadAndWait(browser, url: server.url(for: "/f"))

    // めくり中は openFindBar() を抑止。
    browser.focusBrowser()
    browser.setPeeking(true, animated: false)
    browser.openFindBar()
    XCTAssertFalse(browser.findController.isOpen, "めくり中は Find バーを開かない")
    browser.setPeeking(false, animated: false)

    // Console 評価欄編集中から openFindBar() → 評価欄から退避して Find 欄へ焦点を移す。
    browser.setConsoleOpen(true, focusingBrowser: true)
    flush(window)
    let evalField = try XCTUnwrap(findPopoverTextField(in: browser.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(evalField))
    XCTAssertTrue(browser.isEditingConsoleEval)
    browser.openFindBar()
    XCTAssertTrue(browser.findController.isOpen)
    XCTAssertFalse(browser.isEditingConsoleEval, "Find 開放時に Console 評価欄から退避する")
    _ = try waitFieldEditor(in: browser.findBarHost, window: window, "Find 入力欄へ焦点が移る")
    browser.closeFindBar(focusingBrowser: true)
    browser.setConsoleOpen(false, focusingBrowser: false)

    // 非焦点右シートから openFindBar() → ブラウザへ焦点を揃えて Find 欄を開く。
    let outsider = NSTextField(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
    hosted.underlay.addSubview(outsider)
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertFalse(browser.focusIsInside)
    browser.openFindBar()
    XCTAssertTrue(browser.findController.isOpen)
    XCTAssertTrue(browser.focusIsInside, "非焦点右シートからの openFindBar() でブラウザへ焦点を揃える")
    _ = try waitFieldEditor(in: browser.findBarHost, window: window, "非焦点からも Find 入力欄へ焦点が入る")
  }

  /// 狭幅オーバーレイサイドバーから幅拡大で横並び表示へ戻ると、次ターンに `BrowserLayerView` 自身の焦点が
  /// `WKWebView` へ昇格し、非キー／前面オーバーレイ／下層焦点／URL 編集中では誤昇格しないことを守る。
  func testSidebarOverlayToInlineResizePromotesFocusToWebViewWithGuards() throws {
    let server = try LocalLoopbackHTTPServer(routes: ["/p": "<title>P</title><p>body</p>"])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    var overlayOpen = false
    browser.isHostOverlayPresented = { overlayOpen }
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/p"))
    let webView = try XCTUnwrap(browser.webView)

    // 1. 肯定: 狭幅オーバーレイ開（self 焦点）→ 600pt へ横並び復帰 → 次ターンで WKWebView へ昇格。
    browser.toggleSidebar()
    XCTAssertTrue(browser.isSidebarOverlay)
    XCTAssertTrue(window.firstResponder === browser)
    browser.setSheetRatio(0.60)
    hosted.stage.layoutSubtreeIfNeeded()
    XCTAssertFalse(browser.isSidebarOverlay)
    nextTurn()
    XCTAssertTrue(window.firstResponder === webView, "狭幅オーバーレイ→横並び復帰で WKWebView へ昇格する")

    // 2. 否定ガード: 非キー・前面オーバーレイ・下層焦点では同じ幅拡大＋nextTurn() で昇格しない。
    let outsider = NSTextField(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
    hosted.underlay.addSubview(outsider)
    struct ResizeGuardCase {
      let label: String
      let setup: () -> Void
      let restore: () -> Void
    }
    let cases = [
      ResizeGuardCase(
        label: "非キー窓", setup: { window.isKey = false }, restore: { window.isKey = true }),
      ResizeGuardCase(
        label: "前面オーバーレイ", setup: { overlayOpen = true }, restore: { overlayOpen = false }),
      ResizeGuardCase(
        label: "下層焦点", setup: { _ = window.makeFirstResponder(outsider) },
        restore: { browser.focusBrowser() }),
    ]
    for item in cases {
      browser.setSheetRatio(0.40)
      hosted.stage.layoutSubtreeIfNeeded()
      XCTAssertTrue(browser.isSidebarOverlay)
      XCTAssertTrue(window.makeFirstResponder(browser))
      item.setup()
      browser.setSheetRatio(0.60)
      hosted.stage.layoutSubtreeIfNeeded()
      nextTurn()
      XCTAssertFalse(window.firstResponder === webView, "\(item.label) 中は横並び復帰で WKWebView へ誤昇格しない")
      item.restore()
    }
  }

  /// IME 変換中の `Tab`/`Shift+Tab` 消費、JS ダイアログ `Return` キーリピート抑止（非入力中＋`prompt` 欄）、
  /// および未遷移タブ上のユーティリティポップオーバー 8 キー維持消費を実配線で守る。
  func testIMETabConsumptionJSDialogReturnRepeatGuardAndEmptyTabUtilityKeys() throws {
    try assertIMETabConsumedWithoutBlurOrFocusEscape()
    try assertJSDialogReturnRepeatSuppressedInNonEditingAndPrompt()
    assertEmptyTabUtilityPopoverConsumesAllEightPageAndURLKeys()
  }

  private func assertIMETabConsumedWithoutBlurOrFocusEscape() throws {
    let hosted = hostBrowser()
    let window = hosted.window
    window.autorecalculatesKeyViewLoop = true
    var blurCount = 0
    let fieldHost = NSHostingView(
      rootView: IMETabProbeView(onBlur: { blurCount += 1 }))
    fieldHost.frame = NSRect(x: 20, y: 20, width: 200, height: 30)
    let neighbor = NSTextField(frame: NSRect(x: 240, y: 20, width: 120, height: 24))
    hosted.underlay.addSubview(fieldHost)
    hosted.underlay.addSubview(neighbor)
    hosted.stage.layoutSubtreeIfNeeded()
    window.recalculateKeyViewLoop()

    let field = try XCTUnwrap(findPopoverTextField(in: fieldHost))
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    markComposing(editor, "へんかん")
    XCTAssertTrue(editor.hasMarkedText())

    deliverKeyDown(plainKey("\t", keyCode: 48, in: window), to: window)
    XCTAssertEqual(blurCount, 0, "IME 変換中の Tab で onBlur が発火しない")
    XCTAssertTrue(window.firstResponder === editor, "IME 変換中の Tab で隣接欄へ逃げない")
    XCTAssertTrue(editor.hasMarkedText(), "IME 変換中の Tab で未確定文字列が破棄されない")

    deliverKeyDown(plainKey("\u{19}", keyCode: 48, flags: [.shift], in: window), to: window)
    XCTAssertEqual(blurCount, 0, "IME 変換中の Shift+Tab で onBlur が発火しない")
    XCTAssertTrue(window.firstResponder === editor, "IME 変換中の Shift+Tab で隣接欄へ逃げない")
    XCTAssertTrue(editor.hasMarkedText(), "IME 変換中の Shift+Tab で未確定文字列が破棄されない")
  }

  private func assertJSDialogReturnRepeatSuppressedInNonEditingAndPrompt() throws {
    let server = try LocalLoopbackHTTPServer(routes: ["/d": "<!doctype html><body><p>d</p></body>"])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/d"))
    let runtime = try XCTUnwrap(browser.session.activeRuntime)

    let repeatReturn = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: true, keyCode: 36)!
    let plainReturn = plainKey("\r", keyCode: 36, in: window)

    // 1. 非入力中（confirm 2 件積み）: キーリピート Return は performKeyEquivalent / keyDown とも確定しない。
    var responses: [BrowserJSDialogResponse] = []
    runtime.dialogQueue.enqueue(kind: .confirm(message: "one"), originHost: "127.0.0.1") {
      responses.append($0)
    }
    runtime.dialogQueue.enqueue(kind: .confirm(message: "two"), originHost: "127.0.0.1") {
      responses.append($0)
    }
    XCTAssertTrue(browser.performKeyEquivalent(with: repeatReturn), "リピート Return は消費する")
    XCTAssertTrue(responses.isEmpty, "performKeyEquivalent のリピート Return で確定しない")
    browser.keyDown(with: repeatReturn)
    XCTAssertTrue(responses.isEmpty, "keyDown のリピート Return で確定しない")
    XCTAssertTrue(browser.performKeyEquivalent(with: plainReturn))
    XCTAssertEqual(responses, [.ok(promptText: nil)], "通常 Return で 1 件目のみ確定する")
    browser.keyDown(with: repeatReturn)
    XCTAssertEqual(responses.count, 1, "2 件目へ切り替わった直後のリピート Return も確定しない")
    browser.dialogModel.cancelCurrent()

    // 2. prompt 入力欄編集中: deliverKeyDown 経由のリピート Return で確定せず、通常 Return で確定する。
    var promptResp: BrowserJSDialogResponse?
    runtime.dialogQueue.enqueue(
      kind: .prompt(message: "name", defaultText: "orbe"), originHost: "127.0.0.1"
    ) { promptResp = $0 }
    _ = try waitFieldEditor(in: browser.jsDialogHost, window: window, "prompt 入力欄に焦点")
    deliverKeyDown(repeatReturn, to: window)
    XCTAssertNil(promptResp, "prompt 入力中のリピート Return で確定しない")
    XCTAssertTrue(browser.hasActiveJSDialog)
    deliverKeyDown(plainReturn, to: window)
    XCTAssertEqual(promptResp, .ok(promptText: "orbe"), "通常 Return で prompt を確定する")
  }

  private func assertEmptyTabUtilityPopoverConsumesAllEightPageAndURLKeys() {
    let hosted = hostBrowser()
    let browser = hosted.browser
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    XCTAssertFalse(browser.session.hasLiveWebPage, "前提: 未遷移タブ")
    XCTAssertNil(browser.session.activeHTTPURL)

    let unsupported: [NSEvent] = [
      .key("+"), .key("-"), .key("0"), .key("f"), .key("p"), .key("r"),
      .key("C", [.command, .shift]), .key("O", [.command, .shift]),
    ]
    for kind in [BrowserPopoverState.moreMenu, .downloads] {
      browser.openPopover(kind)
      for event in unsupported {
        XCTAssertTrue(browser.performKeyEquivalent(with: event))
        XCTAssertEqual(
          browser.popoverState, kind,
          "未遷移タブの \(kind) で \(event.charactersIgnoringModifiers ?? "") は閉鎖せず維持消費する")
      }
      XCTAssertTrue(browser.performKeyEquivalent(with: .key("l")))
      XCTAssertNil(browser.popoverState, "未遷移タブでも ⌘L はポップオーバーを閉じて URL 編集へ移る")
      XCTAssertTrue(browser.isEditingURL)
      browser.cancelURLEditing()
    }
  }
}

private struct IMETabProbeView: View {
  @State private var text = ""
  let onBlur: () -> Void

  var body: some View {
    BrowserInlineTextField(
      text: $text, placeholder: "URL", font: Theme.Typography.browserURL,
      focusToken: 0, onCommit: { _ in false }, onCancel: {}, onBlur: onBlur
    )
    .frame(width: 180, height: 26)
  }
}
