import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// URL 編集中クリック遮断とオフライン検索解決、`BrowserInlineTextField` の Undo/Redo 同期・
/// `clearOnCommit` 直後 `⌘Z` 安全・IME 未確定抑止・キーリピート制御、長大 URL の表示／編集上限防御、
/// および裏ページ付き案内カード表示中のピン留め／お気に入り無効化とラベル一致を守る。
extension BrowserLayerViewTests {
  func assertURLEditingHitBlockingAndCommandOptionIFocus(in hosted: Hosted) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    // x = 12 は左端ボタン（x = 8..34）の範囲内かつ URL 編集時 NSTextField（x >= 18）より左側の余白上。
    let stackedButtonPoint = NSPoint(x: 12, y: stageSize.height - 18)
    placeOffscreen(window)
    flush(window)

    // 対の確認: 非編集時に同座標をクリックするとサイドバー開閉が反転する。
    let sidebarInitial = browser.isSidebarOpen
    clickWindowPoint(stackedButtonPoint, in: window)
    XCTAssertNotEqual(browser.isSidebarOpen, sidebarInitial, "前提: 非編集時は同座標でサイドバーボタンが反応する")
    clickWindowPoint(stackedButtonPoint, in: window)
    XCTAssertEqual(browser.isSidebarOpen, sidebarInitial)

    // 1. URL 編集中（実 field editor 焦点確定後）に同座標をクリックしても、
    //    前面に重なる ⋯ / シート切替 / Console / サイドバーボタンはすべて反応せず編集が継続する。
    _ = try beginAndFocusURLField(in: hosted)
    clickWindowPoint(stackedButtonPoint, in: window)
    XCTAssertTrue(browser.isEditingURL, "URL 編集中は前面ボタンへヒットせず編集が継続する")
    XCTAssertNil(browser.popoverState, "URL 編集中は前面に重なる ⋯ ボタンが反応しない")
    XCTAssertFalse(browser.consoleModel.isOpen, "URL 編集中は Console ボタンが反応しない")
    XCTAssertEqual(browser.mode, .full, "URL 編集中はシート切替ボタンが反応しない")
    XCTAssertEqual(browser.isSidebarOpen, sidebarInitial, "URL 編集中はサイドバーボタンが反応しない")

    // 2. 実 field editor に焦点がある状態から ⌘⌥I を押すと、URL 編集を終了し Console を開いて WebView へ揃う。
    let editor = try beginAndFocusURLField(in: hosted)
    XCTAssertTrue(window.firstResponder === editor, "前提: URL 欄の実 field editor に焦点がある")
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("i", [.command, .option])))
    flush(window)
    XCTAssertFalse(browser.isEditingURL, "⌘⌥I でツールバー URL 編集を終了する")
    XCTAssertTrue(browser.consoleModel.isOpen)
    XCTAssertTrue(window.firstResponder === browser.webView, "⌘⌥I 後に WebView へ焦点を揃える")
  }

  func assertOfflineGoogleSearchResolution(in hosted: Hosted) throws {
    let browser = hosted.browser
    let fake = try XCTUnwrap(browser.session.services as? BrowserToolsServicesFake)
    XCTAssertTrue(
      browser.session.setExternalHandoffHost("www.google.com", enabled: true),
      "実インターネット通信を発生させず検索 URL 解決を検証するため www.google.com を外部転送登録する")

    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.40)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.setSidebarOpen(true)
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")

    let expectedToolbarSearch = "https://www.google.com/search?q=swift%20concurrency"
    XCTAssertTrue(browser.commitURLEditing("swift concurrency"))
    XCTAssertFalse(browser.isSidebarOpen, "検索確定で狭幅オーバーレイが閉じる")
    XCTAssertEqual(
      browser.session.activeHandoffState?.url.absoluteString, expectedToolbarSearch)
    XCTAssertEqual(fake.openedExternalURLs.last?.absoluteString, expectedToolbarSearch)

    browser.openNewTab()
    XCTAssertFalse(browser.commitNewTabURL("javascript: alert(1)"), "危険スキームは新タブでも拒否")
    let expectedNewTabSearch = "https://www.google.com/search?q=Error:%20404"
    XCTAssertTrue(browser.commitNewTabURL("Error: 404"))
    XCTAssertEqual(
      browser.session.activeHandoffState?.url.absoluteString, expectedNewTabSearch)
    XCTAssertEqual(fake.openedExternalURLs.last?.absoluteString, expectedNewTabSearch)
  }

  private func repeatKeyEvent(
    _ chars: String, keyCode: UInt16, isRepeat: Bool, in window: NSWindow
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: chars, charactersIgnoringModifiers: chars,
      isARepeat: isRepeat, keyCode: keyCode)!
  }

  /// `BrowserInlineTextField` の欄専用 `UndoManager` による Undo/Redo 同期、`clearOnCommit` 直後 `⌘Z` の
  /// 履歴破棄安全、IME `hasMarkedText()` 中の `onTextChange` 抑止、およびキーリピート制御（URL 欄抑止／
  /// Find 欄 `Return` 連続移動許可・`Esc` リピート抑止）を守る。
  func testInlineTextFieldUndoSyncIMEGuardClearOnCommitAndKeyRepeatContract() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><body><p>alpha one, alpha two</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let browser = hosted.browser
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/page"))

    try assertFindFieldUndoRedoIMEAndRepeatContract(in: hosted)
    try assertConsoleEvalClearOnCommitResetsUndoAndURLIgnoresKeyRepeat(in: hosted)
  }

  private func assertFindFieldUndoRedoIMEAndRepeatContract(in hosted: Hosted) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    browser.openFindBar()
    let findEditor = try waitFieldEditor(in: browser.findBarHost, window: window, "Find 入力欄焦点")

    // 1. IME 未確定文字では onTextChange が発火せず FindController.query を汚染しない。
    XCTAssertEqual(browser.findController.query, "")
    markComposing(findEditor, "にほん")
    findEditor.didChangeText()
    XCTAssertEqual(browser.findController.query, "", "IME 未確定文字は onTextChange を抑止する")
    findEditor.unmarkText()
    findEditor.string = ""

    // 2. 入力 → Undo (⌘Z) → Redo (⌘⇧Z) が FindController.query と同期する。
    let undo = try XCTUnwrap(findEditor.undoManager, "欄専用 UndoManager が提供される")
    undo.removeAllActions()
    let full = NSRange(location: 0, length: (findEditor.string as NSString).length)
    XCTAssertTrue(findEditor.shouldChangeText(in: full, replacementString: "alpha"))
    findEditor.replaceCharacters(in: full, with: "alpha")
    findEditor.didChangeText()
    pumpMain(until: { browser.findController.totalMatches == 2 }, timeout: 5, "alpha 2 件一致")
    XCTAssertEqual(browser.findController.query, "alpha")

    undo.undo()
    XCTAssertEqual(findEditor.string, "")
    XCTAssertEqual(browser.findController.query, "", "Undo で入力欄文字列と query が同期する")

    undo.redo()
    XCTAssertEqual(findEditor.string, "alpha")
    XCTAssertEqual(browser.findController.query, "alpha", "Redo で入力欄文字列と query が同期する")
    pumpMain(until: { browser.findController.totalMatches == 2 }, timeout: 5, "Redo 後の再一致")
    XCTAssertEqual(browser.findController.displayCurrentNumber, 1)

    // 3. Find 欄は ignoresKeyRepeatOnCommit == false のため Return リピートで次候補へ進み、Esc リピートは閉じない。
    deliverKeyDown(repeatKeyEvent("\r", keyCode: 36, isRepeat: true, in: window), to: window)
    pumpMain(
      until: { browser.findController.displayCurrentNumber == 2 }, timeout: 5,
      "Find 欄では Return リピートで連続移動できる")
    deliverKeyDown(repeatKeyEvent("\u{1B}", keyCode: 53, isRepeat: true, in: window), to: window)
    XCTAssertTrue(browser.findController.isOpen, "Esc リピートでは Find バーを閉じない")
    deliverKeyDown(repeatKeyEvent("\u{1B}", keyCode: 53, isRepeat: false, in: window), to: window)
    XCTAssertFalse(browser.findController.isOpen, "単打 Esc で Find バーが閉じる")
  }

  private func assertConsoleEvalClearOnCommitResetsUndoAndURLIgnoresKeyRepeat(
    in hosted: Hosted
  ) throws {
    let (window, browser) = (hosted.window, hosted.browser)

    // 1. Console 評価欄（clearOnCommit == true）: 確定直後の undo 履歴が空で ⌘Z でも例外・文字復活しない。
    browser.setConsoleOpen(true, focusingBrowser: false)
    flush(window)
    let evalField = try XCTUnwrap(findEditableTextField(in: browser.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(evalField))
    let evalEditor = try waitFieldEditor(
      in: browser.consoleDrawerHost, window: window, "Console 評価欄焦点")
    let evalUndo = try XCTUnwrap(evalEditor.undoManager)
    let emptyRange = NSRange(location: 0, length: (evalEditor.string as NSString).length)
    XCTAssertTrue(evalEditor.shouldChangeText(in: emptyRange, replacementString: "1 + 2"))
    evalEditor.replaceCharacters(in: emptyRange, with: "1 + 2")
    evalEditor.didChangeText()
    nextTurn()
    XCTAssertTrue(evalUndo.canUndo, "前提: 確定前は undo 履歴がある")

    deliverKeyDown(repeatKeyEvent("\r", keyCode: 36, isRepeat: true, in: window), to: window)
    XCTAssertEqual(evalEditor.string, "1 + 2", "Console 評価欄の Return リピートは確定しない")

    deliverKeyDown(repeatKeyEvent("\r", keyCode: 36, isRepeat: false, in: window), to: window)
    XCTAssertEqual(evalEditor.string, "", "単打 Return で評価確定し入力欄が空になる")
    XCTAssertFalse(evalUndo.canUndo, "clearOnCommit で undo 履歴を破棄する")
    evalUndo.undo()
    XCTAssertEqual(evalEditor.string, "", "確定直後の undo でもクラッシュ・復活しない")
    browser.setConsoleOpen(false, focusingBrowser: false)

    // 2. URL 欄（ignoresKeyRepeatOnCommit == true）: Return / Esc リピートを消費し編集を維持する。
    let urlEditor = try beginAndFocusURLField(in: hosted)
    replaceAll("https://repeat-blocked.example", in: urlEditor)
    deliverKeyDown(repeatKeyEvent("\r", keyCode: 36, isRepeat: true, in: window), to: window)
    XCTAssertTrue(browser.isEditingURL, "URL 欄では Return リピートで確定しない")
    deliverKeyDown(repeatKeyEvent("\u{1B}", keyCode: 53, isRepeat: true, in: window), to: window)
    XCTAssertTrue(browser.isEditingURL, "URL 欄では Esc リピートで取消しない")
    deliverKeyDown(repeatKeyEvent("\u{1B}", keyCode: 53, isRepeat: false, in: window), to: window)
    XCTAssertFalse(browser.isEditingURL, "単打 Esc で URL 編集を取り消す")
  }

  /// 長大 URL の表示パス上限（2,048 スカラー）と編集欄上限（32,768 文字）、および上限超過 URL を
  /// 未変更のまま確定したときに元の完全 URL が復元・維持される契約を守る。
  func testLongURLDisplayCapEditingCapAndUnchangedCommitPreservesFullURL() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/long": "<!doctype html><title>Long</title><p>ok</p>"
    ])
    defer { server.stop() }
    let longQuery = String(repeating: "a", count: 35_000)
    let longURL = try XCTUnwrap(
      URL(string: "\(server.url(for: "/long").absoluteString)?q=\(longQuery)"))

    // 1. 純関数境界: 表示パスは 2,048 スカラー上限、編集初期値は 32,768 文字上限。
    let displayed = try XCTUnwrap(BrowserURLInput.display(longURL, isSecure: false))
    XCTAssertEqual(displayed.path.unicodeScalars.count, BrowserURLInput.maxDisplayPathLength)
    XCTAssertEqual(displayed.raw, longURL.absoluteString)
    let capped = BrowserURLInput.cappedEditingText(longURL.absoluteString)
    XCTAssertTrue(capped.wasTruncated)
    XCTAssertEqual(capped.text.count, BrowserURLInput.maxEditingURLLength)

    // 2. 実ブラウザで history.replaceState による超長大 URL を編集開始 → 未変更確定で完全 URL 保持。
    let hosted = hostBrowser()
    let browser = hosted.browser
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/long"))
    let webView = try XCTUnwrap(browser.webView)
    var replaced = false
    let replaceScript = "history.replaceState(null, '', '/long?q=' + 'a'.repeat(35000));"
    webView.evaluateJavaScript(replaceScript) { _, _ in
      DispatchQueue.main.async { replaced = true }
    }
    pumpMain(
      until: { replaced && (browser.toolbar.rawURL.count > BrowserURLInput.maxEditingURLLength) },
      timeout: 5, "history.replaceState による長大 URL がツールバーへ反映される")
    let fullRawURL = browser.toolbar.rawURL
    XCTAssertEqual(
      browser.toolbar.displayURL?.path.unicodeScalars.count, BrowserURLInput.maxDisplayPathLength)

    browser.beginURLEditing()
    XCTAssertEqual(browser.toolbar.editingText.count, BrowserURLInput.maxEditingURLLength)
    XCTAssertNotNil(browser.toolbar.truncatedEditOriginal)
    XCTAssertTrue(browser.commitURLEditing(browser.toolbar.editingText))
    XCTAssertEqual(
      browser.lastRequestedURL?.absoluteString, fullRawURL,
      "上限超過 URL を未変更確定すると元の完全 URL を保持して遷移する")

    // 3. 編集して別 URL を確定すると truncatedEditOriginal を破棄し新しい URL へ遷移する。
    let shortURL = server.url(for: "/long")
    browser.beginURLEditing()
    XCTAssertTrue(browser.commitURLEditing(shortURL.absoluteString))
    XCTAssertEqual(browser.lastRequestedURL, shortURL)
  }

  /// 裏ページ付き外部転送案内カード表示中は、サイドバー右クリックメニュー・セッション `moveTab`・
  /// ツールバー `⋯` メニューのすべてでピン留め／お気に入り変更が無効化され、`⋯` メニューには現在区分に応じた
  /// 無効ラベル（`PINNED` → ピン留めを外す、`Favorites` → お気に入りに登録済み）が表示される。
  func testUnderlyingHandoffCardDisablesPinAndFavoriteAcrossContextMenuSessionAndMoreMenu() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>Page</title><p>ok</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let free = try XCTUnwrap(session.store.freeSpaces.first)
    XCTAssertTrue(session.selectSpace(.free(free.id)))
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    let pageURL = server.url(for: "/page")
    let handoffURL = URL(string: "https://handoff.example/doc")!
    let tab = try XCTUnwrap(
      session.openTab(in: free.id, section: .today, url: pageURL, activate: true))
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    pumpMain(until: { finishes >= 1 }, timeout: 5, "裏ページ読込完了")

    // 1. BrowserContextMenu: hasUnderlyingHandoffPage == true では区分変更系のみ無効・close は有効。
    assertContextMenuDisablesSectionChangesDuringHandoff(spaceId: free.id, pageURL: pageURL)

    // 2. 同一 URL・同一タブの TODAY / PINNED / Favorites 各区分で裏ページ付き案内カード中の
    //    session.moveTab・onTogglePin 抑止と ⋯ メニュー描画差分（現在区分ラベル維持）を検証する。
    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    let todayShot = try captureHandoffMoreMenuSnapshot(
      browser: browser, window: window, handoffURL: handoffURL)
    XCTAssertFalse(session.moveTab(tab.id, to: .pinned), "裏ページ付き案内カード中は PINNED 昇格を拒否")
    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(session.store.tab(id: tab.id)?.section, .today)
    browser.closePopover()

    XCTAssertTrue(session.goBack())
    XCTAssertNil(session.activeHandoffState)
    XCTAssertTrue(session.moveTab(tab.id, to: .pinned))
    let pinnedShot = try captureHandoffMoreMenuSnapshot(
      browser: browser, window: window, handoffURL: handoffURL)
    XCTAssertFalse(session.moveTab(tab.id, to: .today), "裏ページ付き案内カード中は TODAY 降格を拒否")
    XCTAssertFalse(session.moveTab(tab.id, to: .favorite), "裏ページ付き案内カード中はお気に入り化を拒否")
    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(session.store.tab(id: tab.id)?.section, .pinned)
    browser.closePopover()

    XCTAssertTrue(session.goBack())
    XCTAssertNil(session.activeHandoffState)
    XCTAssertTrue(session.moveTab(tab.id, to: .favorite))
    let favoriteShot = try captureHandoffMoreMenuSnapshot(
      browser: browser, window: window, handoffURL: handoffURL)
    XCTAssertFalse(session.moveTab(tab.id, to: .pinned))
    browser.closePopover()

    XCTAssertTrue(
      bitmapDiffers(todayShot, pinnedShot),
      "TODAY と PINNED の裏ページ付き案内カード中で ⋯ のピン留め行ラベルが現在区分どおりに描き分けられる")
    XCTAssertTrue(
      bitmapDiffers(pinnedShot, favoriteShot),
      "PINNED と Favorites の裏ページ付き案内カード中で ⋯ のピン留め行ラベルが現在区分どおりに描き分けられる")
    XCTAssertTrue(
      bitmapDiffers(todayShot, favoriteShot),
      "TODAY と Favorites の裏ページ付き案内カード中で ⋯ のピン留め行ラベルが現在区分どおりに描き分けられる")
  }

  private func captureHandoffMoreMenuSnapshot(
    browser: BrowserLayerView, window: OrbeWindowFake, handoffURL: URL
  ) throws -> NSBitmapImageRep {
    browser.load(handoffURL)
    XCTAssertEqual(browser.session.activeHandoffState?.hasUnderlyingPage, true)
    browser.openPopover(.moreMenu)
    flush(window)
    nextTurn()
    flush(window)
    return try renderViewSnapshot(browser.popoverHost)
  }

  private func assertContextMenuDisablesSectionChangesDuringHandoff(spaceId: UUID, pageURL: URL) {
    for section in [BrowserTabSection.today, .pinned, .favorite] {
      let sample = BrowserTab(
        id: UUID(), spaceId: spaceId, section: section, position: 0, url: pageURL, title: "T",
        createdAt: Date(), lastActiveAt: Date())
      for entry in BrowserContextMenu.tabItems(
        for: sample, in: .free, hasUnderlyingHandoffPage: true)
      {
        if case .action(let action, _, let isEnabled) = entry {
          XCTAssertEqual(
            isEnabled, action == .close,
            "裏ページ付き案内カード中 (\(section)) の \(action) は close 以外無効")
        }
      }
      for entry in BrowserContextMenu.tabItems(
        for: sample, in: .free, hasUnderlyingHandoffPage: false)
      {
        if case .action(_, _, let isEnabled) = entry {
          XCTAssertTrue(isEnabled, "通常時 (\(section)) はすべて有効")
        }
      }
    }
  }

  private func findEditableTextField(in root: NSView) -> NSTextField? {
    if let field = root as? NSTextField, field.isEditable { return field }
    for sub in root.subviews {
      if let found = findEditableTextField(in: sub) { return found }
    }
    return nil
  }
}
