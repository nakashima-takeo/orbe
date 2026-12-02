import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実窓 `WindowController` におけるブラウザ所有 4 キー（`⌘L`/`⌘J`/`⌘⇧O`/`⌘⌥I`）の他面隔離
/// （端末素通し・エディター/ボード無動作消費）、新設 4 境界（JS ダイアログ・ユーティリティポップオーバー・
/// Find バー・Console 評価欄）の `Tab`/`Shift+Tab` 封じ込め、新 3 入力欄の IME 変換中保護、
/// および多層 `Esc` 解除順を E2E で守る。
///
/// 壊れると何が起きるか。端末やエディター操作中に `⌘L`/`⌘J`/`⌘⌥I` がブラウザを勝手に開く、
/// Find/Console/JS ダイアログから `Tab` が背後の端末・エディターへ漏れる、日本語変換中の `⌘B`/`Esc` で
/// 変換が吹き飛ぶ、あるいは `Esc` 1 回で複数層が意図せず崩れる。
extension WindowControllerBrowserTests {
  /// ブラウザ所有 4 キーは端末焦点時に素通し（ブラウザへ非介入）、エディター/ボード焦点時に無動作消費され、
  /// ブラウザ焦点時のみブラウザツールとして実行される。
  @MainActor
  func testBrowserOwnedKeysRespectFaceIsolationAcrossTerminalEditorBoardAndBrowser() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("face-iso", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let docURL = try caseFile("face-iso/note.txt", "hello")
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ], window: window)
    window.isKey = true
    let tab = try XCTUnwrap(wc.activeTab)
    _ = try tab.group.editor.open(docURL, as: .pinned)
    let fakeServices = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)
    let pageURL = URL(string: "https://docs.orbe.dev/isolation")!

    // 1. 右シート開中でも端末焦点時は ⌘L/⌘J/⌘⇧O/⌘⌥I を素通し（false）しブラウザへ介入しない。
    wc.setBrowserMode(.sheet, animated: false)
    _ = wc.browserSession.openTab(section: .today, url: pageURL, activate: true)
    window.makeFirstResponder(tab.surface)
    XCTAssertFalse(wc.browserView.focusIsInside)
    let browserOwned: [NSEvent] = [
      .key("l"), .key("j"), .key("O", [.command, .shift]), .key("i", [.command, .option]),
    ]
    for event in browserOwned {
      XCTAssertFalse(window.performKeyEquivalent(with: event), "端末焦点時はブラウザ所有キーを素通しする")
    }
    XCTAssertFalse(wc.browserView.isEditingURL, "端末焦点中の ⌘L でブラウザ URL 編集を始めない")
    XCTAssertNil(wc.browserView.popoverState, "端末焦点中の ⌘J でダウンロードを開かない")
    XCTAssertFalse(wc.browserView.consoleModel.isOpen, "端末焦点中の ⌘⌥I で Console を開かない")
    XCTAssertTrue(fakeServices.openedExternalURLs.isEmpty, "端末焦点中の ⌘⇧O で外部起動しない")

    // 2. エディター焦点時はブラウザ所有 4 キーを無動作消費し、ブラウザへ介入しない。
    wc.toggleEditorFace()
    tab.group.view.editor.focusEditor()
    XCTAssertFalse(wc.browserView.focusIsInside)
    for event in browserOwned {
      XCTAssertTrue(window.performKeyEquivalent(with: event), "エディター焦点時は無動作消費する")
    }
    XCTAssertFalse(wc.browserView.isEditingURL)
    XCTAssertNil(wc.browserView.popoverState)
    XCTAssertFalse(wc.browserView.consoleModel.isOpen)
    XCTAssertTrue(fakeServices.openedExternalURLs.isEmpty)

    // 3. ボード焦点時も無動作消費しブラウザへ介入しない。
    wc.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    XCTAssertEqual(wc.current.selection, .board)
    for event in browserOwned {
      XCTAssertTrue(window.performKeyEquivalent(with: event), "ボード焦点時は無動作消費する")
    }
    XCTAssertFalse(wc.browserView.isEditingURL)
    XCTAssertNil(wc.browserView.popoverState)
    XCTAssertFalse(wc.browserView.consoleModel.isOpen)
    XCTAssertTrue(fakeServices.openedExternalURLs.isEmpty)

    // 4. ブラウザ焦点中は ⌘L / ⌘J / ⌘⌥I / ⌘⇧O がブラウザツールとして実窓経路で動く。
    wc.switchWorkspace(to: 0)
    wc.browserView.focusBrowser()
    XCTAssertTrue(window.performKeyEquivalent(with: .key("O", [.command, .shift])))
    XCTAssertEqual(fakeServices.openedExternalURLs, [pageURL], "ブラウザ焦点中の ⌘⇧O で外部起動する")
    XCTAssertTrue(window.performKeyEquivalent(with: .key("l")))
    XCTAssertTrue(wc.browserView.isEditingURL)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("i", [.command, .option])))
    XCTAssertFalse(wc.browserView.isEditingURL, "⌘⌥I で URL 編集を終えて Console を開く")
    XCTAssertTrue(wc.browserView.consoleModel.isOpen)
    XCTAssertTrue(window.performKeyEquivalent(with: .key("j")))
    XCTAssertEqual(wc.browserView.popoverState, .downloads)
  }

  /// 新設 4 境界（JS ダイアログ・ユーティリティポップオーバー・Find バー・Console 評価欄）の
  /// `Tab`/`Shift+Tab` 封じ込め、新 3 入力欄の IME 変換中保護、および多層 `Esc` 解除順を守る。
  @MainActor
  func testNewToolKeyLoopBoundariesIMEProtectionAndLayeredEscapeOrder() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("tool-loop", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let docURL = try caseFile("tool-loop/doc.txt", "body")
    let server = try LocalLoopbackHTTPServer(routes: [
      "/p": "<!doctype html><title>T</title><p>findme</p>"
    ])
    defer { server.stop() }

    let window = OrbeWindowFake()
    window.autorecalculatesKeyViewLoop = true
    let wc = try restore(
      [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ], window: window)
    window.isKey = true
    let tab = try XCTUnwrap(wc.activeTab)
    _ = try tab.group.editor.open(docURL, as: .pinned)
    wc.toggleEditorFace()
    wc.setBrowserMode(.full, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/p"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "ページ読込完了")
    wc.browserView.focusBrowser()
    layout(wc)

    try assertFindAndConsoleKeyLoopAndIME(in: wc, window: window)
    try assertUtilityPopoverAndJSDialogKeyLoopAndIME(in: wc, window: window)
    try assertLayeredEscapeOrder(in: wc, window: window)
  }

  @MainActor
  private func assertFindAndConsoleKeyLoopAndIME(in wc: WindowController, window: OrbeWindowFake)
    throws
  {
    // 1. Find バー編集中: 境界 findBarHost ＋ IME 変換中 ⌘B / Esc 素通し。
    XCTAssertTrue(window.performKeyEquivalent(with: .key("f")))
    let findEditor = try waitEditor(in: wc.browserView.findBarHost, window: window, "Find 欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.findBarHost)
    try assertKeyViewStaysInside(wc.browserView.findBarHost, in: window, label: "Find バー編集中")

    let esc = keyEvent("\u{1B}", keyCode: 53, in: window)
    markComposing(findEditor)
    XCTAssertFalse(window.performKeyEquivalent(with: .key("b")), "Find 欄 IME 変換中は ⌘B を素通し")
    XCTAssertFalse(window.performKeyEquivalent(with: esc), "Find 欄 IME 変換中は Esc を素通し")
    XCTAssertEqual(wc.browserMode, .full, "Find 欄の IME 変換中は ⌘B でブラウザを閉じない")
    XCTAssertTrue(wc.browserView.findController.isOpen, "Find 欄の IME 変換中は Esc で閉じない")
    findEditor.unmarkText()
    wc.browserView.closeFindBar(focusingBrowser: true)

    // 2. Console 評価欄編集中: 境界 consoleDrawerHost ＋ IME 変換中 ⌘B / Esc 素通し。
    XCTAssertTrue(window.performKeyEquivalent(with: .key("i", [.command, .option])))
    layout(wc)
    let evalField = try XCTUnwrap(findFirstTextField(in: wc.browserView.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(evalField))
    let evalEditor = try waitEditor(
      in: wc.browserView.consoleDrawerHost, window: window, "Console 評価欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.consoleDrawerHost)
    try assertKeyViewStaysInside(
      wc.browserView.consoleDrawerHost, in: window, label: "Console 評価欄編集中")

    markComposing(evalEditor)
    XCTAssertFalse(
      window.performKeyEquivalent(with: .key("b")), "Console 評価欄 IME 変換中は ⌘B を素通し")
    XCTAssertFalse(window.performKeyEquivalent(with: esc), "Console 評価欄 IME 変換中は Esc を素通し")
    XCTAssertEqual(wc.browserMode, .full, "Console 評価欄の IME 変換中は ⌘B でブラウザを閉じない")
    XCTAssertTrue(window.firstResponder === evalEditor, "Console 評価欄の IME 変換中は Esc で焦点を失わない")
    XCTAssertTrue(wc.browserView.isEditingConsoleEval)
    evalEditor.unmarkText()
    wc.browserView.setConsoleOpen(false, focusingBrowser: true)
  }

  @MainActor
  private func assertUtilityPopoverAndJSDialogKeyLoopAndIME(
    in wc: WindowController, window: OrbeWindowFake
  ) throws {
    // 3. ユーティリティポップオーバー (.moreMenu): 境界 popoverHost。
    wc.browserView.toggleMoreMenuPopover()
    layout(wc)
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.popoverHost)
    try assertKeyViewStaysInside(
      wc.browserView.popoverHost, allowingHost: wc.browserView, in: window, label: "⋯ メニュー表示中")
    wc.browserView.closePopover()
    wc.browserView.focusBrowser()

    // 4. JS ダイアログ (prompt): 境界 jsDialogHost ＋ IME 変換中 ⌘B / Esc 素通し。
    let runtime = try XCTUnwrap(wc.browserSession.activeRuntime)
    var promptResult: BrowserJSDialogResponse?
    runtime.dialogQueue.enqueue(
      kind: .prompt(message: "name", defaultText: "orbe"), originHost: "127.0.0.1"
    ) { promptResult = $0 }
    let promptEditor = try waitEditor(
      in: wc.browserView.jsDialogHost, window: window, "JS prompt 入力欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.jsDialogHost)
    try assertKeyViewStaysInside(wc.browserView.jsDialogHost, in: window, label: "JS prompt 編集中")

    let esc = keyEvent("\u{1B}", keyCode: 53, in: window)
    markComposing(promptEditor)
    XCTAssertFalse(window.performKeyEquivalent(with: .key("b")), "JS prompt IME 変換中は ⌘B を素通し")
    XCTAssertFalse(window.performKeyEquivalent(with: esc), "JS prompt IME 変換中は Esc を素通し")
    XCTAssertEqual(wc.browserMode, .full, "JS prompt の IME 変換中は ⌘B でブラウザを閉じない")
    XCTAssertNil(promptResult, "IME 変換中はダイアログをキャンセルしない")
    promptEditor.unmarkText()
    wc.browserView.dialogModel.cancelCurrent()
    XCTAssertEqual(promptResult, .cancel)

    // 5. 実窓配線での JS ダイアログ抑止・即キャンセル（前面オーバーレイ・非キー窓・端末焦点・実 WKWebView）。
    try assertRealWindowJSDialogSuppressionAndCancellation(in: wc, window: window, runtime: runtime)
  }

  @MainActor
  private func assertRealWindowJSDialogSuppressionAndCancellation(
    in wc: WindowController, window: OrbeWindowFake, runtime: BrowserTabRuntime
  ) throws {
    // 前面オーバーレイ出現: 待機中ダイアログを即キャンセルし、focusBrowser() で WebView へ焦点を戻さない。
    var cancelledByOverlay = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "ov"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByOverlay = true }
    }
    XCTAssertTrue(wc.browserView.hasActiveJSDialog)
    wc.showHelp()
    XCTAssertTrue(cancelledByOverlay, "前面オーバーレイ出現で待機中 JS ダイアログを即キャンセルする")
    XCTAssertFalse(wc.browserView.hasActiveJSDialog)
    XCTAssertTrue(
      window.firstResponder !== runtime.webView,
      "前面オーバーレイ表示中は focusBrowser() で WebView へ焦点を戻さない")
    XCTAssertFalse(wc.browserView.canPresentJSDialog(forTab: runtime.tabId))
    wc.dismissPalette()
    nextTurn()

    // 右シート＋ブラウザ焦点から非キー窓化（didResignKeyNotification）で即キャンセル・提示拒否。
    wc.setBrowserMode(.sheet, animated: false)
    // 冒頭で開いたエディター面を閉じ、右シート背後の端末面を可視状態へ戻す。
    wc.toggleEditorFace()
    layout(wc)
    wc.browserView.focusBrowser()
    var cancelledByResignKey = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "nokey"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByResignKey = true }
    }
    window.isKey = false
    XCTAssertTrue(cancelledByResignKey, "実窓 didResignKeyNotification で待機中ダイアログを即キャンセルする")
    XCTAssertFalse(wc.browserView.canPresentJSDialog(forTab: runtime.tabId))
    window.isKey = true

    // 右シート＋ブラウザ焦点で端末側をクリック（firstResponder 移動）すると即キャンセルし端末焦点を奪い返さない。
    wc.browserView.focusBrowser()
    var cancelledByTermFocus = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "blur"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByTermFocus = true }
    }
    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    XCTAssertFalse(termSurface.isHiddenOrHasHiddenAncestor, "端末面が可視であること")
    XCTAssertTrue(window.makeFirstResponder(termSurface))
    XCTAssertTrue(cancelledByTermFocus, "端末焦点移動で待機中ダイアログを即キャンセルする")
    XCTAssertTrue(window.firstResponder === termSurface, "キャンセル時にブラウザへ焦点を奪い返さない")
    XCTAssertFalse(wc.browserView.canPresentJSDialog(forTab: runtime.tabId))

    // 端末焦点のまま背後 Web ページが confirm / prompt を呼んでも即キャンセル応答し端末焦点を奪わない。
    var bgResult: String?
    runtime.webView.evaluateJavaScript(
      "JSON.stringify({ c: confirm('bg'), p: prompt('bg', 'd') })"
    ) { value, _ in DispatchQueue.main.async { bgResult = value as? String } }
    pumpMain(until: { bgResult != nil }, timeout: 5, "端末焦点中の背後 confirm/prompt が即キャンセル応答する")
    XCTAssertEqual(bgResult, #"{"c":false,"p":null}"#)
    XCTAssertFalse(wc.browserView.hasActiveJSDialog)
    XCTAssertTrue(window.firstResponder === termSurface)
    wc.setBrowserMode(.full, animated: false)
  }

  @MainActor
  private func assertLayeredEscapeOrder(in wc: WindowController, window: OrbeWindowFake) throws {
    let esc = keyEvent("\u{1B}", keyCode: 53, in: window)
    // Find 開中 → Esc で Find 閉鎖。
    wc.browserView.openFindBar()
    wc.browserView.focusBrowser()
    XCTAssertTrue(wc.browserView.findController.isOpen)
    XCTAssertTrue(window.performKeyEquivalent(with: esc))
    XCTAssertFalse(wc.browserView.findController.isOpen, "通常ページ＋Find 開中の Esc で Find を閉じる")

    // 狭幅オーバーレイ＋URL 編集中 → field editor 焦点中の主経路で 1 回目 URL 取消、2 回目オーバーレイ閉鎖。
    wc.setBrowserMode(.sheet, animated: false)
    wc.browserView.setSheetRatio(0.40)
    layout(wc)
    wc.browserView.setSidebarOpen(true)
    wc.browserView.beginURLEditing()
    _ = try waitEditor(in: wc.browserView.barHost, window: window, "狭幅オーバーレイ URL 欄に焦点")
    XCTAssertTrue(wc.browserView.isSidebarOverlay)
    XCTAssertTrue(wc.browserView.isEditingURL)
    XCTAssertFalse(
      window.performKeyEquivalent(with: esc), "field editor 焦点中の Esc は素通しして cancelOperation へ渡す")
    deliverKeyDown(esc, to: window)
    XCTAssertFalse(wc.browserView.isEditingURL, "1 回目の Esc で URL 編集だけ取り消す")
    XCTAssertTrue(wc.browserView.isSidebarOpen, "1 回目の Esc ではオーバーレイを閉じない")
    XCTAssertTrue(window.performKeyEquivalent(with: esc))
    XCTAssertFalse(wc.browserView.isSidebarOpen, "2 回目の Esc で狭幅オーバーレイを閉じる")
  }

  private func findFirstTextField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable { return field }
    for child in view.subviews {
      if let found = findFirstTextField(in: child) { return found }
    }
    return nil
  }
}
