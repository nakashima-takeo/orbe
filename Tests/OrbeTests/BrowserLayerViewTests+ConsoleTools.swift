import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserLayerView` の Console / Network 統合——ツールバー赤エラーバッジの 4 段ライブ投影・
/// 非アクティブタブ遮断・タブ切替差し替え・クリア連動、および `updateProfile` への MCP 公開表示追従を守る。
///
/// 壊れると何が起きるか。エラー発生時にツールバー赤バッジがライブ点灯しない、裏タブのエラーが
/// 表タブの件数へ混入する、タブ切替やクリアでバッジ件数が取り残される、あるいはプロファイルの
/// MCP 公開設定を切り替えても Console ドロワーフッタの表示が逆のまま残る。
extension BrowserLayerViewTests {
  /// ツールバー赤エラーバッジの 4 段ライブ投影・非アクティブタブ遮断・タブ切替差し替え・クリア連動を守る。
  func testConsoleErrorBadgeLiveProjectionActiveTabIsolationSwitchAndClear() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": "<!doctype html><body><p>page A</p></body>",
      "/b": "<!doctype html><body><p>page B</p></body>",
    ])
    defer { server.stop() }

    let hosted = hostBrowser()
    let browser = hosted.browser
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    // 1. 4 段ライブ投影（ドロワー閉のまま）: WebView console.error → Runtime → Session → Toolbar。
    loadAndWait(browser, url: server.url(for: "/a"))
    let tabA = try XCTUnwrap(browser.session.store.activeTab)
    let runtimeA = try XCTUnwrap(browser.session.activeRuntime)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0)
    XCTAssertTrue(browser.consoleModel.activeLog === runtimeA.consoleLog)

    runtimeA.webView.evaluateJavaScript("console.error('a-err');", completionHandler: nil)
    pumpMain(
      until: { browser.toolbar.consoleErrorCount == 1 }, timeout: 5,
      "ドロワー閉でもアクティブタブのエラーがツールバー赤バッジへライブ投影される")

    // 2. 別タブへ切替えるとバッジと activeLog が差し替わり、非アクティブタブのエラーは遮断される。
    browser.openNewTab()
    loadAndWait(browser, url: server.url(for: "/b"))
    let runtimeB = try XCTUnwrap(browser.session.activeRuntime)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "タブ切替で新タブの 0 件へ差し替わる")
    XCTAssertTrue(browser.consoleModel.activeLog === runtimeB.consoleLog)

    runtimeA.consoleLog.appendConsoleEntry(level: .error, message: "bg-a")
    XCTAssertEqual(runtimeA.consoleLog.errorCount, 2)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "非アクティブタブのエラーはツールバーへ漏れない")

    // 対の確かめ: アクティブタブのエラー追記は同期直後にツールバーへ反映される。
    runtimeB.consoleLog.appendConsoleEntry(level: .error, message: "fg-b")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 1, "アクティブタブのエラーは同期直後に反映される")

    // 3. タブ切替差し替え（B → A → 未遷移空タブ → A）。
    _ = browser.session.selectTab(tabA.id)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 2, "タブ A へ戻すと蓄積済み 2 件へ差し替わる")
    XCTAssertTrue(browser.consoleModel.activeLog === runtimeA.consoleLog)

    browser.openNewTab()
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "未遷移空タブでは 0 件・activeLog nil")
    XCTAssertNil(browser.consoleModel.activeLog)

    _ = browser.session.selectTab(tabA.id)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 2)

    // 4. クリア連動（ドロワーアクション経由および consoleLog.clear() 4 段ライブ経路の双方）。
    browser.consoleActions.onClear()
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "onClear でツールバー赤バッジも 0 になる")
    XCTAssertTrue(runtimeA.consoleLog.entries.isEmpty)

    runtimeA.consoleLog.appendConsoleEntry(level: .error, message: "again")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 1)
    runtimeA.consoleLog.clear()
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "clear() の onChange でもツールバーが 0 になる")

    // 5. 大量エラーでもツールバー表示件数は 100（99+ 表示上限）へクランプされる。
    for idx in 0..<120 {
      runtimeA.consoleLog.appendConsoleEntry(level: .error, message: "burst-\(idx)")
    }
    XCTAssertEqual(runtimeA.consoleLog.errorCount, 120)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 100, "ツールバー赤バッジ件数は 100 で上限クランプする")
  }

  /// Console ドロワーを開いたまま `session.updateProfile` で現在プロファイルの `mcpAllowed` を切り替えると、
  /// `syncConsoleState()` を呼ばなくてもフッタ表示が即座に追従することを守る。
  func testConsoleDrawerMCPFooterTracksProfileUpdate() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.setConsoleOpen(true)
    flush(window)

    let activeSpace = try XCTUnwrap(browser.session.store.activeSpace)
    let activeProfile = try XCTUnwrap(browser.session.store.profile(id: activeSpace.profileId))
    let otherProfile = try XCTUnwrap(
      browser.session.store.profiles.first { $0.id != activeProfile.id })

    let initialRep = try renderConsoleFooterSnapshot(browser.consoleDrawerHost)

    // 別プロファイルの変更では現在表示中のフッタは変化しない。
    _ = browser.session.updateProfile(
      otherProfile.id, name: otherProfile.name, color: otherProfile.color,
      mcpAllowed: !otherProfile.mcpAllowed)
    flush(window)
    nextTurn()
    let afterOtherRep = try renderConsoleFooterSnapshot(browser.consoleDrawerHost)
    XCTAssertFalse(
      bitmapDiffers(initialRep, afterOtherRep),
      "非アクティブプロファイルの変更でフッタ表示は変化しない")

    // 現在プロファイルを反転: syncConsoleState() 非呼出でも @Observable 購読でフッタが反転描画される。
    _ = browser.session.updateProfile(
      activeProfile.id, name: activeProfile.name, color: activeProfile.color,
      mcpAllowed: !activeProfile.mcpAllowed)
    flush(window)
    nextTurn()
    let toggledRep = try renderConsoleFooterSnapshot(browser.consoleDrawerHost)
    XCTAssertTrue(
      bitmapDiffers(initialRep, toggledRep),
      "updateProfile で現在プロファイルの mcpAllowed を反転するとフッタ表示が即座に追従する")

    // 再反転で初期描画へ完全に戻る。
    _ = browser.session.updateProfile(
      activeProfile.id, name: activeProfile.name, color: activeProfile.color,
      mcpAllowed: activeProfile.mcpAllowed)
    flush(window)
    nextTurn()
    let restoredRep = try renderConsoleFooterSnapshot(browser.consoleDrawerHost)
    XCTAssertFalse(
      bitmapDiffers(initialRep, restoredRep), "元へ戻すとフッタ描画も初期状態へ戻る")
  }

  /// Console 評価欄の IME 変換中 `Esc` 保護と非 IME `Esc` キャンセル（`cancelConsoleEval`）、
  /// 評価欄編集中からの Console 閉鎖時同期退避、および URL 編集中・狭幅オーバーレイ開中からの
  /// `openFindBar()` 排他調停を守る。
  func testConsoleEvalEscCancelIMEProtectionCloseReclaimAndOpenFindBarArbitration() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><body><p>find-target</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/page"))
    let webView = try XCTUnwrap(browser.webView)

    // 1. Console 評価欄: IME 変換中 Esc は保護し、非 IME Esc は cancelConsoleEval で WebView へ戻す。
    browser.setConsoleOpen(true, focusingBrowser: false)
    flush(window)
    let evalEditor = try focusConsoleEvalEditor(in: browser, window: window)
    markComposing(evalEditor, "へんかん")
    deliverKeyDown(plainKey("\u{1B}", keyCode: 53, in: window), to: window)
    XCTAssertTrue(browser.isEditingConsoleEval, "IME 変換中 Esc では評価欄編集を維持する")
    XCTAssertTrue(window.firstResponder === evalEditor)

    evalEditor.unmarkText()
    deliverKeyDown(plainKey("\u{1B}", keyCode: 53, in: window), to: window)
    XCTAssertFalse(browser.consoleModel.isEvalFocused, "非 IME Esc で評価欄フォーカスを解除する")
    XCTAssertTrue(browser.consoleModel.isOpen, "評価欄 Esc はドロワー自体は閉じない")
    XCTAssertTrue(window.firstResponder === webView, "非 IME Esc で WebView へ焦点が戻る")

    // 2. 評価欄編集中に Console ドロワーを閉じる: NSWindow へ落ちず同期退避する。
    _ = try focusConsoleEvalEditor(in: browser, window: window)
    var droppedToWindow = false
    window.onFirstResponderChange = { next in
      if next === window { droppedToWindow = true }
    }
    browser.setConsoleOpen(false, focusingBrowser: false)
    XCTAssertFalse(droppedToWindow, "評価欄編集中からの閉鎖で焦点が NSWindow へ落ちない")
    XCTAssertFalse(browser.consoleModel.isEvalFocused)
    XCTAssertTrue(window.firstResponder === browser)

    browser.setConsoleOpen(true, focusingBrowser: false)
    flush(window)
    _ = try focusConsoleEvalEditor(in: browser, window: window)
    droppedToWindow = false
    browser.setConsoleOpen(false, focusingBrowser: true)
    XCTAssertFalse(droppedToWindow)
    XCTAssertTrue(window.firstResponder === webView)

    // 3. openFindBar() 排他調停: URL 編集中および狭幅オーバーレイ開中から呼ぶと双方を閉じて開く。
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.40)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.setSidebarOpen(true)
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")
    _ = try beginAndFocusURLField(in: hosted)
    XCTAssertTrue(browser.isEditingURL, "前提: URL 編集中")
    browser.openFindBar()
    flush(window)
    XCTAssertFalse(browser.isEditingURL, "openFindBar() で URL 編集を終了する")
    XCTAssertFalse(browser.isSidebarOpen, "openFindBar() で狭幅オーバーレイを閉じる")
    XCTAssertTrue(browser.findController.isOpen, "排他調停後に Find バーを開く")
  }

  /// `.textSelection(.enabled)` による読み取り専用 `NSTextView`（`isEditable == false`）が
  /// Console 評価欄編集や JS プロンプト入力欄と誤認されず、ショートカット実行とログ消去時の同期焦点復帰を保つ。
  func testReadOnlyLogAndDialogTextSelectionDoesNotHijackShortcutsAndReclaimsFocusOnClear() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/ro": "<!doctype html><body><p>readonly-test</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/ro"))
    let webView = try XCTUnwrap(browser.webView)
    let runtime = try XCTUnwrap(browser.session.activeRuntime)

    // 1. Console ログ行の .textSelection(.enabled) 非編集テキストを実クリックして焦点を移す。
    placeOffscreen(window)
    runtime.consoleLog.appendConsoleEntry(level: .error, message: "selectable-log-line")
    browser.setConsoleOpen(true, focusingBrowser: false)
    flush(window)
    nextTurn()
    flush(window)
    let roLogTarget = try XCTUnwrap(
      findSelectableReadOnlyTextControl(in: browser.consoleDrawerHost),
      "前提: Console ログ行に .textSelection(.enabled) の読み取り専用テキストビューが存在する")
    clickViewCenter(roLogTarget, in: window)
    let roLogResponder = try XCTUnwrap(window.firstResponder as? NSView)
    XCTAssertTrue(
      roLogResponder.isDescendant(of: browser.consoleDrawerHost),
      "前提: クリックした読み取り専用ログ行へ焦点が移る")
    if let tv = roLogResponder as? NSTextView {
      XCTAssertFalse(tv.isEditable, "前提: 読み取り専用テキストビューは isEditable == false")
    }
    XCTAssertFalse(browser.isEditingConsoleEval, "読み取り専用テキスト選択中は評価欄編集中と誤認しない")
    XCTAssertFalse(browser.isTextEditorInside(browser.consoleDrawerHost))

    // 読み取り専用ログ選択中でも ⌘R ショートカットが機能し、クリアで空になると焦点が NSWindow へ落ちない。
    let reloadsBefore = server.requestCount(for: "/ro")
    var reloadFinished = false
    browser.onNavigationFinish = { reloadFinished = true }
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("r")))
    pumpMain(
      until: { server.requestCount(for: "/ro") > reloadsBefore && reloadFinished }, timeout: 5,
      "読み取り専用ログ選択中でも ⌘R 再読込ショートカットが動作する")
    browser.onNavigationFinish = nil

    runtime.consoleLog.appendConsoleEntry(level: .error, message: "clear-me")
    flush(window)
    nextTurn()
    flush(window)
    pumpMain(
      until: { self.findSelectableReadOnlyTextControl(in: browser.consoleDrawerHost) != nil },
      timeout: 5, "再追記したログ行の読み取り専用テキストビューが再構築される")
    let roBeforeClear = try XCTUnwrap(
      findSelectableReadOnlyTextControl(in: browser.consoleDrawerHost))
    clickViewCenter(roBeforeClear, in: window)
    var droppedToWindow = false
    window.onFirstResponderChange = { next in
      if next === window { droppedToWindow = true }
    }
    browser.consoleActions.onClear()
    XCTAssertFalse(droppedToWindow, "ログ消去時に読み取り専用選択からの焦点が NSWindow へ落ちない")
    XCTAssertTrue(window.firstResponder === webView, "ログ消去後に WebView へ焦点が戻る")
    browser.setConsoleOpen(false, focusingBrowser: true)

    // 2. JS alert ダイアログ本文の読み取り専用テキスト選択中でも Return で確定できる。
    try assertReadOnlyDialogBodySelectionAllowsReturnConfirm(
      browser: browser, runtime: runtime, window: window)
  }

  private func assertReadOnlyDialogBodySelectionAllowsReturnConfirm(
    browser: BrowserLayerView, runtime: BrowserTabRuntime, window: OrbeWindowFake
  ) throws {
    var alertResponse: BrowserJSDialogResponse?
    runtime.dialogQueue.enqueue(kind: .alert(message: "selectable-alert"), originHost: "127.0.0.1")
    {
      alertResponse = $0
    }
    flush(window)
    nextTurn()
    flush(window)
    let roDialogTarget = try XCTUnwrap(
      findSelectableReadOnlyTextControl(in: browser.jsDialogHost),
      "前提: JS ダイアログ本文に .textSelection(.enabled) の読み取り専用テキストビューが存在する")
    clickViewCenter(roDialogTarget, in: window)
    XCTAssertTrue(
      (window.firstResponder as? NSView)?.isDescendant(of: browser.jsDialogHost) == true,
      "前提: クリックしたダイアログ本文へ焦点が移る")
    XCTAssertFalse(browser.isTextEditorInside(browser.jsDialogHost))
    XCTAssertTrue(browser.performKeyEquivalent(with: plainKey("\r", keyCode: 36, in: window)))
    XCTAssertEqual(alertResponse, .ok(promptText: nil), "ダイアログ本文の読み取り専用選択中でも Return で確定する")

    // 3. 非編集・選択可能 NSTextView（isEditable == false）も入力欄編集と誤認しない。
    let roContainer = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
    let roTextView = NSTextView(frame: roContainer.bounds)
    roTextView.isEditable = false
    roTextView.isSelectable = true
    roContainer.addSubview(roTextView)
    browser.belowBar.addSubview(roContainer)
    defer { roContainer.removeFromSuperview() }
    XCTAssertTrue(window.makeFirstResponder(roTextView))
    XCTAssertTrue(window.firstResponder === roTextView)
    XCTAssertFalse(roTextView.isEditable)
    XCTAssertFalse(
      browser.isTextEditorInside(roContainer), "isEditable == false の NSTextView は入力欄編集と誤認しない")
  }

  private func clickViewCenter(_ view: NSView, in window: NSWindow) {
    let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    deliverClick(at: center, in: window)
    flush(window)
  }

  private func focusConsoleEvalEditor(
    in browser: BrowserLayerView, window: OrbeWindowFake
  ) throws -> NSTextView {
    let field = try XCTUnwrap(findEditableConsoleTextField(in: browser.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(field))
    return try waitFieldEditor(in: browser.consoleDrawerHost, window: window, "Console 評価欄焦点")
  }

  private func findEditableConsoleTextField(in root: NSView) -> NSTextField? {
    if let field = root as? NSTextField, field.isEditable { return field }
    for sub in root.subviews {
      if let found = findEditableConsoleTextField(in: sub) { return found }
    }
    return nil
  }

  private func findSelectableReadOnlyTextControl(in root: NSView) -> NSView? {
    if let tv = root as? NSTextView, !tv.isEditable, tv.isSelectable { return tv }
    if let field = root as? NSTextField, !field.isEditable, field.isSelectable { return field }
    if String(describing: type(of: root)).contains("TextInteraction") { return root }
    for sub in root.subviews {
      if let found = findSelectableReadOnlyTextControl(in: sub) { return found }
    }
    return nil
  }

  private func renderConsoleFooterSnapshot(_ host: NSView) throws -> NSBitmapImageRep {
    host.layoutSubtreeIfNeeded()
    let footerHeight = Int(Theme.Layout.browserConsoleFooterHeight)
    let width = Int(host.bounds.width)
    XCTAssertGreaterThan(width, 0, "前提: Console ドロワーが非ゼロ幅でレイアウトされている")
    let yOrigin: CGFloat = host.isFlipped ? host.bounds.height - CGFloat(footerHeight) : 0
    let footerRect = NSRect(x: 0, y: yOrigin, width: CGFloat(width), height: CGFloat(footerHeight))
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: footerHeight, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: width * 4, bitsPerPixel: 32))
    rep.size = footerRect.size
    host.cacheDisplay(in: footerRect, to: rep)
    return rep
  }
}
