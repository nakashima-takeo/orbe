import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実窓 `OrbeWindow` / `WindowController` における Z=2 キービュー循環封じ込め（`Tab` / `Shift+Tab`）、
/// URL 編集中 `⌘R` 再読込抑止の実窓検証、および単一降下ゲート経由 `availableWithoutTabs` 5 コマンド＋`⌘⇧C` の
/// 転送・抑止を E2E で守る。
extension WindowControllerBrowserTests {
  func keyEvent(
    _ chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: chars, charactersIgnoringModifiers: chars,
      isARepeat: false, keyCode: keyCode)!
  }

  func waitEditor(in host: NSView, window: NSWindow, _ label: String) throws -> NSTextView {
    flush(window)
    pumpMain(
      until: { (window.firstResponder as? NSTextView)?.isDescendant(of: host) == true }, label)
    return try XCTUnwrap(window.firstResponder as? NSTextView)
  }

  func markComposing(_ editor: NSTextView, _ text: String = "へんかん") {
    editor.setMarkedText(
      text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(editor.hasMarkedText(), "前提: IME 変換中")
  }

  // MARK: - 実窓 OrbeWindow のキービュー循環封じ込め

  /// `autorecalculatesKeyViewLoop == true` の実窓 `OrbeWindow` で、全面ブラウザ（遷移済み WebView・
  /// 空画面・URL 編集中・新タブ入力中）およびポップオーバー表示中（メイン画面・フォーム入力中）から
  /// `Tab` / `Shift+Tab`（`selectNextKeyView` / `selectPreviousKeyView` / `selectKeyView(following:/preceding:)`
  /// および実キー配送）を行っても、キービュー循環が Z=2 やポップオーバーを脱出して背後へ漏洩しない。
  @MainActor
  func testKeyViewLoopContainmentBlocksEscapeFromBrowserAndPopoverToUnderlay() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("keyloop-doc", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let docURL = try caseFile("keyloop-doc/note.txt", "body")
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>P</title><input id='i' value='ok'>"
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
    layout(wc)

    // 1. 対の確認: 右シート非焦点（下層エディターに焦点）時は封じ込め境界が nil。
    wc.setBrowserMode(.sheet, animated: false)
    tab.group.view.editor.focusEditor()
    XCTAssertFalse(wc.browserView.focusIsInside)
    XCTAssertNil(window.keyViewContainmentBoundary?(), "非焦点時は下層キービュー循環を遮らない")

    // 2. 全面ブラウザ遷移済み WebView: 境界は webView 固定で Tab / Shift+Tab が背後へ抜けない。
    wc.setBrowserMode(.full, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/page"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "キービュー循環テスト用ページ読込")
    let webView = try XCTUnwrap(wc.browserView.webView)
    wc.browserView.focusBrowser()
    layout(wc)
    XCTAssertTrue(window.keyViewContainmentBoundary?() === webView)
    try assertFullBrowserHostOverlayKeyLoopIsolation(in: wc, webView: webView, window: window)
    try assertKeyViewStaysInside(webView, in: window, label: "遷移済み WebView")

    // 3. URL 編集中・新タブ入力中・ポップオーバー・狭幅オーバーレイの封じ込め。
    try assertEditingAndPopoverKeyLoopContainment(in: wc, window: window)
    try assertNarrowSidebarOverlayKeyLoopContainment(in: wc, window: window)
  }

  @MainActor
  private func assertEditingAndPopoverKeyLoopContainment(
    in wc: WindowController, window: OrbeWindow
  ) throws {
    // ツールバー URL 編集中: 実キー配送で isEditingURL 維持 + API 経路で barHost 内に封じ込め。
    wc.browserView.beginURLEditing()
    let urlEditor = try waitEditor(in: wc.browserView.barHost, window: window, "ツールバー URL 欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.barHost)
    deliverTabAndBacktab(in: window) { key in
      XCTAssertTrue(wc.browserView.isEditingURL, "URL 編集中の \(key) で編集が終了しない")
      XCTAssertTrue(window.firstResponder === urlEditor, "URL 編集中の \(key) で焦点維持")
    }
    try assertKeyViewStaysInside(wc.browserView.barHost, in: window, label: "ツールバー URL 編集中")
    wc.browserView.cancelURLEditing()

    // 新タブ入力欄編集中: 実キー配送で isInputFocused 維持 + API 経路で newTabHost 内に封じ込め。
    wc.browserView.openNewTab()
    let newTabEditor = try waitEditor(
      in: wc.browserView.newTabHost, window: window, "新タブ入力欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.newTabHost)
    deliverTabAndBacktab(in: window) { key in
      XCTAssertTrue(wc.browserView.newTabModel.isInputFocused, "新タブ編集中の \(key) で焦点維持")
      XCTAssertTrue(window.firstResponder === newTabEditor, "新タブ編集中の \(key) で焦点維持")
    }
    try assertKeyViewStaysInside(wc.browserView.newTabHost, in: window, label: "新タブ入力欄編集中")

    // ポップオーバーフォーム入力中: 境界は popoverHost で背面・下層へ漏れない。
    wc.browserView.openPopover(.createSpace)
    _ = try waitEditor(in: wc.browserView.popoverHost, window: window, "ポップオーバーフォーム入力欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.popoverHost)
    try assertKeyViewStaysInside(wc.browserView.popoverHost, in: window, label: "ポップオーバーフォーム編集中")

    // .profile ポップオーバーメイン画面: 境界は popoverHost（非編集中ホスト browserView のみ許容）。
    wc.browserView.openPopover(.profile)
    flush(window)
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.popoverHost)
    XCTAssertTrue(window.firstResponder === wc.browserView)
    try assertKeyViewStaysInside(
      wc.browserView.popoverHost, allowingHost: wc.browserView, in: window,
      label: "ポップオーバーメイン画面")
    wc.browserView.closePopover()
  }

  @MainActor
  private func assertNarrowSidebarOverlayKeyLoopContainment(
    in wc: WindowController, window: OrbeWindow
  ) throws {
    wc.browserView.setSheetRatio(0.40)  // 400pt < 520pt
    wc.setBrowserMode(.sheet, animated: false)
    layout(wc)
    wc.browserView.toggleSidebar()
    XCTAssertTrue(wc.browserView.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")

    // 1. 狭幅オーバーレイ非編集中: 境界は sidebarContainer（非編集中ホスト browserView のみ許容）。
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.sidebarContainer)
    try assertKeyViewStaysInside(
      wc.browserView.sidebarContainer, allowingHost: wc.browserView, in: window,
      label: "狭幅オーバーレイ非編集中")
    XCTAssertFalse(wc.browserView.isEditingNewTabURL, "暗幕背面の newTabHost へ貫通していない")

    // 2. 狭幅オーバーレイ＋ツールバー URL 編集中: 境界は barHost で暗幕背面・サイドバー・下層へ漏れない。
    wc.browserView.beginURLEditing()
    let overlayURLEditor = try waitEditor(
      in: wc.browserView.barHost, window: window, "狭幅オーバーレイ URL 欄に焦点")
    XCTAssertTrue(window.keyViewContainmentBoundary?() === wc.browserView.barHost)
    deliverTabAndBacktab(in: window) { key in
      XCTAssertTrue(wc.browserView.isEditingURL, "狭幅オーバーレイ URL 編集中の \(key) で編集維持")
      XCTAssertTrue(window.firstResponder === overlayURLEditor, "狭幅オーバーレイ URL 編集中の \(key) で焦点維持")
    }
    try assertKeyViewStaysInside(wc.browserView.barHost, in: window, label: "狭幅オーバーレイ URL 編集中")
    wc.browserView.cancelURLEditing()

    // Esc 1 回で狭幅オーバーレイが閉じる（暗幕背面貫通で isEditingNewTabURL になっていないことの実証）。
    XCTAssertTrue(wc.window.performKeyEquivalent(with: keyEvent("\u{1B}", keyCode: 53, in: window)))
    XCTAssertFalse(wc.browserView.isSidebarOpen, "直後の Esc 1 回でオーバーレイが閉じる")
  }

  @MainActor
  func assertKeyViewStaysInside(
    _ boundary: NSView, allowingHost: NSView? = nil, in window: OrbeWindow, label: String
  ) throws {
    window.recalculateKeyViewLoop()
    let start = try XCTUnwrap(fieldEditorHost(in: window), "\(label): 起点ビュー取得")
    assertOutboundKeyViewEdgeExists(from: start, outside: boundary, label: label)

    for _ in 0..<3 {
      window.selectNextKeyView(nil)
      assertResponderInside(
        boundary, allowingHost: allowingHost, in: window, label: "\(label) selectNextKeyView")
      window.selectPreviousKeyView(nil)
      assertResponderInside(
        boundary, allowingHost: allowingHost, in: window, label: "\(label) selectPreviousKeyView")
      if let host = fieldEditorHost(in: window) {
        window.selectKeyView(following: host)
        assertResponderInside(
          boundary, allowingHost: allowingHost, in: window,
          label: "\(label) selectKeyView(following:)")
        window.selectKeyView(preceding: host)
        assertResponderInside(
          boundary, allowingHost: allowingHost, in: window,
          label: "\(label) selectKeyView(preceding:)")
      }
      deliverTabAndBacktab(in: window) { key in
        assertResponderInside(
          boundary, allowingHost: allowingHost, in: window, label: "\(label) \(key)")
      }
    }
  }

  @MainActor
  private func deliverTabAndBacktab(in window: OrbeWindow, verify: (String) -> Void) {
    deliverKeyDown(keyEvent("\t", keyCode: 48, in: window), to: window)
    verify("Tab")
    deliverKeyDown(keyEvent("\u{19}", keyCode: 48, flags: [.shift], in: window), to: window)
    verify("Shift+Tab")
  }

  @MainActor
  private func fieldEditorHost(in window: NSWindow) -> NSView? {
    if let tv = window.firstResponder as? NSTextView, tv.isFieldEditor,
      let host = tv.delegate as? NSView
    {
      return host
    }
    return window.firstResponder as? NSView
  }

  @MainActor
  private func assertOutboundKeyViewEdgeExists(
    from start: NSView, outside boundary: NSView, label: String
  ) {
    func hasOutsideEdge(step: (NSView) -> NSView?) -> Bool {
      var current: NSView? = start
      for _ in 0..<64 {
        guard let next = current.flatMap(step) else { return false }
        if !(next === boundary || next.isDescendant(of: boundary)) { return true }
        if next === start { return false }
        current = next
      }
      return false
    }
    XCTAssertTrue(
      hasOutsideEdge { $0.nextValidKeyView } || hasOutsideEdge { $0.previousValidKeyView },
      "\(label): 前提として recalculateKeyViewLoop 後に境界外へ抜けるキービュー辺が存在する")
  }

  @MainActor
  private func assertResponderInside(
    _ boundary: NSView, allowingHost: NSView? = nil, in window: OrbeWindow, label: String
  ) {
    guard let responder = window.firstResponder as? NSView else {
      return XCTFail("\(label): firstResponder が NSView のまま境界内に留まる")
    }
    let allowed =
      responder === boundary || responder.isDescendant(of: boundary)
      || (allowingHost != nil && responder === allowingHost)
    XCTAssertTrue(
      allowed,
      "\(label): firstResponder(\(type(of: responder))) が境界(\(type(of: boundary)))の外へ漏洩した")
  }

  // MARK: - 実窓 URL 編集中 ⌘R 抑止・availableWithoutTabs 単一降下ゲート

  /// 実窓経路で URL 編集中（ツールバー／新タブ）の `⌘R` は同期で再読込を開始せず（対の通常時は
  /// `isProvisionalNavigation == true`）、単一降下ゲート経由の `availableWithoutTabs` 5 コマンドは
  /// ブラウザ通常焦点時・クローム入力欄編集中（URL 欄は編集終了を伴う）で起動し、フォームポップオーバー中のみ抑止される。
  @MainActor
  func testWindowCommandRSuppressionAndAvailableWithoutTabsGate() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/r": .sequence([
        .html("<!doctype html><title>R1</title><p>1</p>"),
        .html("<!doctype html><title>R2</title><p>2</p>"),
      ])
    ])
    defer { server.stop() }
    let window = OrbeWindowFake()
    let wc = try restore(
      [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain])],
      window: window)
    window.isKey = true
    wc.setBrowserMode(.sheet, animated: false)

    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/r"))
    pumpMain(until: { finishes >= 1 && wc.browserView.webView?.title == "R1" }, timeout: 5, "R1 完了")

    // 対の肯定: 通常時 ⌘R は同期で isProvisionalNavigation == true になり R2 へ遷移。
    wc.browserView.focusBrowser()
    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("r")))
    XCTAssertTrue(wc.browserView.isProvisionalNavigation, "通常時 ⌘R は同期で再読込を開始する")
    pumpMain(until: { finishes >= 2 && wc.browserView.webView?.title == "R2" }, timeout: 5, "R2 完了")

    // 否定: ツールバー URL 編集中および新タブ入力欄編集中の ⌘R は同期で再読込を抑止する。
    wc.browserView.beginURLEditing()
    flush(window)
    pumpMain(
      until: {
        (window.firstResponder as? NSTextView)?.isDescendant(of: wc.browserView.barHost) == true
      }, "ツールバー URL 欄に焦点")
    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("r")))
    XCTAssertFalse(wc.browserView.isProvisionalNavigation, "ツールバー URL 編集中は ⌘R 再読込を抑止")
    XCTAssertEqual(wc.browserView.webView?.title, "R2")
    XCTAssertNil(wc.statusModel.editingIndex)
    wc.browserView.cancelURLEditing()

    // 新タブ入力欄編集中も ⌘R 再読込・タブ改名を抑止する。
    wc.browserView.openNewTab()
    _ = try waitEditor(in: wc.browserView.newTabHost, window: window, "新タブ入力欄に焦点")
    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("r")))
    XCTAssertFalse(wc.browserView.isProvisionalNavigation, "新タブ入力欄編集中も ⌘R 再読込を抑止")
    XCTAssertNil(wc.statusModel.editingIndex)
    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("w")))

    // availableWithoutTabs のパレット転送 5 コマンド（⌘⇧C はブラウザ側コピー）: 通常焦点時・URL 編集中は起動、ポップオーバー中は抑止。
    try assertAvailableWithoutTabsPaletteCommands(in: wc, window: window)
  }

  @MainActor
  private func assertAvailableWithoutTabsPaletteCommands(
    in wc: WindowController, window: OrbeWindow
  ) throws {
    struct PaletteCase {
      let event: NSEvent
      let overlay: AppShellModel.Overlay
      let label: String
    }
    let cases: [PaletteCase] = [
      PaletteCase(event: .key("S", [.command, .shift]), overlay: .workspacePalette, label: "⌘⇧S"),
      PaletteCase(event: .key("A", [.command, .shift]), overlay: .agentPalette, label: "⌘⇧A"),
      PaletteCase(
        event: .key("X", [.command, .shift]), overlay: .worktreePalette, label: "⌘⇧X"),
      PaletteCase(event: .key(","), overlay: .settingsPalette, label: "⌘,"),
      PaletteCase(event: .key("h"), overlay: .help, label: "⌘H"),
    ]

    for item in cases {
      wc.browserView.focusBrowser()
      XCTAssertTrue(
        wc.window.performKeyEquivalent(with: item.event), "\(item.label): ブラウザ焦点時は消費転送")
      XCTAssertEqual(wc.presentedOverlay, item.overlay, "\(item.label): 対象オーバーレイが起動する")
      wc.dismissPalette()
      nextTurn()
    }

    // ⌘⇧C はブラウザ焦点時にクリーン URL コピーとして消費し、エージェントパレットは起動しない。
    wc.browserView.focusBrowser()
    XCTAssertTrue(wc.window.performKeyEquivalent(with: .key("C", [.command, .shift])))
    XCTAssertEqual(wc.presentedOverlay, .none, "⌘⇧C はブラウザ側コピーとして処理しパレットを起動しない")

    // URL 編集中（ツールバー）でも文字編集非衝突の 5 キーは URL 編集を終了してパレットを起動する。
    for item in cases {
      wc.browserView.beginURLEditing()
      flush(window)
      pumpMain(
        until: {
          (window.firstResponder as? NSTextView)?.isDescendant(of: wc.browserView.barHost) == true
        }, "URL 欄編集中")
      XCTAssertTrue(
        wc.window.performKeyEquivalent(with: item.event), "\(item.label): URL 編集中から転送")
      XCTAssertFalse(wc.browserView.isEditingURL, "\(item.label): 転送時に URL 編集を終了する")
      XCTAssertEqual(wc.presentedOverlay, item.overlay, "\(item.label): 対象オーバーレイが起動する")
      wc.dismissPalette()
      nextTurn()
    }

    // フォームポップオーバー表示中は 5 キーとも抑止され overlay == .none のまま。
    wc.browserView.openPopover(.profile)
    for item in cases {
      XCTAssertTrue(
        wc.window.performKeyEquivalent(with: item.event), "\(item.label): ポップオーバー中は抑止消費")
      XCTAssertEqual(wc.presentedOverlay, .none, "\(item.label): ポップオーバー中はパレットを起動しない")
    }
    wc.browserView.closePopover()
  }
}
