import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserLayerView` の空タブ初回ダウンロード復帰（新タブ画面表示・下書き消去・焦点復帰）、
/// JS ダイアログ `prompt` 編集キー素通し対非入力中消費・`syncActiveJSDialog` の環境外事前キャンセル・
/// 長大サブドメイン見出しの先頭省略（`.head`）を守る。
extension BrowserLayerViewTests {
  /// 空タブ初回ダウンロード切替後に `BrowserLayerView` が新タブ画面へ復帰し、
  /// `newTabModel.inputText` を消去して `window.firstResponder === browser` へ戻すことを守る。
  func testEmptyTabInitialDownloadRecoveryRestoresNewTabViewClearsDraftAndRefocusesBrowser() throws
  {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"ui-rec.bin\"")],
        body: Data("hello".utf8))
    ])
    defer { server.stop() }

    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    let tab = try XCTUnwrap(browser.session.openTab(url: nil, activate: true))
    browser.newTabModel.inputText = "typed-draft"
    var dlDone = false
    browser.session.downloadManager.onDownloadCompleted = { _ in dlDone = true }

    browser.load(server.url(for: "/dl"))
    XCTAssertTrue(browser.newTabHost.isHidden, "前提: 遷移開始直後は新タブ画面が隠れる")
    pumpMain(
      until: { dlDone && browser.session.runtimes[tab.id] == nil && !browser.newTabHost.isHidden },
      timeout: 8, "空タブ初回ダウンロード後に新タブ画面へ復帰する")
    nextTurn()
    XCTAssertFalse(browser.newTabHost.isHidden, "空タブ復帰で新タブ画面が再表示される")
    XCTAssertEqual(browser.newTabModel.inputText, "", "空タブ復帰で新タブ入力下書きを消去する")
    XCTAssertTrue(window.firstResponder === browser, "空タブ復帰で焦点がブラウザ本体へ戻る")
    XCTAssertNil(browser.toolbar.displayURL)
  }

  /// 空 `TODAY` タブ初回ダウンロード復帰の 2 段階解放が、URL 欄編集中・ポップオーバー・狭幅オーバーレイの
  /// クローム対話を強制中断・焦点奪取しないことを守る。
  func testEmptyTabDownloadRecoveryPreservesURLInputPopoverAndSidebarOverlay() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"keep-chrome.bin\"")],
        body: Data("ok".utf8))
    ])
    defer { server.stop() }
    let dlURL = server.url(for: "/dl")

    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    var dlCount = 0
    browser.session.downloadManager.onDownloadCompleted = { _ in dlCount += 1 }

    // 1. URL 欄編集中: 編集状態・入力テキスト・field editor 焦点を維持したまま新タブ画面へ戻る。
    let tab1 = try XCTUnwrap(browser.session.openTab(url: nil, activate: true))
    browser.load(dlURL)
    let editor = try beginAndFocusURLField(in: hosted)
    editor.string = "https://draft.example"
    pumpMain(
      until: { dlCount == 1 && browser.session.runtimes[tab1.id] == nil }, timeout: 8,
      "URL 編集中の空タブダウンロード復帰完了")
    XCTAssertNil(browser.mountedRuntime)
    XCTAssertFalse(browser.newTabHost.isHidden)
    XCTAssertTrue(browser.isEditingURL, "空タブダウンロード復帰で URL 欄編集を終了しない")
    XCTAssertEqual(editor.string, "https://draft.example")
    XCTAssertTrue(window.firstResponder === editor, "URL 欄 field editor の焦点を維持する")
    browser.cancelURLEditing()

    // 2. ポップオーバー表示中: ポップオーバーと焦点を維持したまま新タブ画面へ戻る。
    let tab2 = try XCTUnwrap(browser.session.openTab(url: nil, activate: true))
    browser.load(dlURL)
    browser.openPopover(.profile)
    pumpMain(
      until: { dlCount == 2 && browser.session.runtimes[tab2.id] == nil }, timeout: 8,
      "ポップオーバー表示中の空タブダウンロード復帰完了")
    XCTAssertTrue(browser.isPopoverOpen)
    XCTAssertTrue(window.firstResponder === browser)
    browser.closePopover()

    // 3. 狭幅オーバーレイサイドバー表示中: オーバーレイと焦点を維持したまま新タブ画面へ戻る。
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    hosted.stage.layoutSubtreeIfNeeded()
    let tab3 = try XCTUnwrap(browser.session.openTab(url: nil, activate: true))
    browser.load(dlURL)
    browser.toggleSidebar()
    XCTAssertTrue(browser.isSidebarOverlay)
    pumpMain(
      until: { dlCount == 3 && browser.session.runtimes[tab3.id] == nil }, timeout: 8,
      "狭幅オーバーレイ表示中の空タブダウンロード復帰完了")
    XCTAssertTrue(browser.isSidebarOverlay)
    XCTAssertTrue(window.firstResponder === browser)
  }

  /// JS ダイアログ `prompt` テキスト入力中は `⌘⇧←/→`・`⌘↑/↓` を編集欄へ素通しし、
  /// 非入力中（`alert` / ボタン領域）では無動作消費して上位転送しないことを守る。
  func testJSDialogPromptPassesThroughEditKeysWhileNonEditingConsumesThem() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/dlg": "<!doctype html><body><p>dlg</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    var commands: [WindowCommand] = []
    browser.onWindowCommand = { commands.append($0) }
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/dlg"))
    let runtime = try XCTUnwrap(browser.session.activeRuntime)

    // 1. prompt テキスト入力中: ⌘⇧←/→・⌘↑/↓ をテキスト入力欄へ素通しし、上位タブ切替へ流さない。
    runtime.dialogQueue.enqueue(
      kind: .prompt(message: "name", defaultText: "hello world"), originHost: "127.0.0.1"
    ) { _ in }
    flush(window)
    pumpMain(
      until: {
        (window.firstResponder as? NSTextView)?.isDescendant(of: browser.jsDialogHost) == true
      },
      timeout: 5, "JS prompt 入力欄へ焦点が入る")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    let len = (editor.string as NSString).length
    editor.setSelectedRange(NSRange(location: len, length: 0))

    let cmdShiftLeft = specialKey(.leftArrow, keyCode: 123, flags: [.command, .shift], in: window)
    let cmdShiftRight = specialKey(
      .rightArrow, keyCode: 124, flags: [.command, .shift], in: window)
    let cmdUp = specialKey(.upArrow, keyCode: 126, flags: [.command], in: window)
    let cmdDown = specialKey(.downArrow, keyCode: 125, flags: [.command], in: window)
    for event in [cmdShiftLeft, cmdShiftRight, cmdUp, cmdDown] {
      XCTAssertFalse(
        browser.performKeyEquivalent(with: event), "prompt テキスト入力中は編集キーを素通しする")
    }
    let consumedInPrompt: [NSEvent] = [
      .key("}", [.command, .shift]), .key("{", [.command, .shift]),
      .key(","), .key("S", [.command, .shift]),
      .key("+"), .key("r"), .key("j"),
    ]
    for event in consumedInPrompt {
      XCTAssertTrue(
        browser.performKeyEquivalent(with: event),
        "prompt 入力中は非矢印タブ切替・上位コマンド・ブラウザ操作キーを無動作消費する")
    }
    XCTAssertTrue(commands.isEmpty, "prompt テキスト入力中のコマンドでタブ切替や上位操作を発火しない")
    XCTAssertFalse(browser.isPopoverOpen)
    XCTAssertEqual(browser.session.activeZoomPercent, BrowserZoom.defaultPercent)
    XCTAssertFalse(browser.isProvisionalNavigation)
    deliverKeyDown(cmdShiftLeft, to: window)
    XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: len), "⌘⇧← で行頭選択できる")
    browser.dialogModel.cancelCurrent()

    // 2. 非入力中（alert で jsDialogHost 焦点）: 4 キーすべてを無動作消費し上位へ漏らさない。
    runtime.dialogQueue.enqueue(kind: .alert(message: "info"), originHost: "127.0.0.1") { _ in }
    XCTAssertTrue(window.firstResponder === browser.jsDialogHost)
    for event in [cmdShiftLeft, cmdShiftRight, cmdUp, cmdDown] {
      XCTAssertTrue(browser.performKeyEquivalent(with: event), "非入力中 JS ダイアログは編集キーを消費する")
    }
    XCTAssertTrue(commands.isEmpty)
    browser.dialogModel.cancelCurrent()
  }

  /// `syncActiveJSDialog()` が環境条件外（閉鎖・めくり・非焦点・非キー・前面オーバーレイ）で
  /// ダイアログ提示や `jsDialogHost` 焦点移動を行う前に事前キャンセルすることを守る。
  func testSyncActiveJSDialogPreCancelsOutsideHostingEnvironmentWithoutFocusingHost() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/dlg": "<!doctype html><body><p>dlg</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/dlg"))
    let runtime = try XCTUnwrap(browser.session.activeRuntime)

    var everFocusedDialogHost = false
    window.onFirstResponderChange = { responder in
      if let view = responder as? NSView,
        view === browser.jsDialogHost || view.isDescendant(of: browser.jsDialogHost)
      {
        everFocusedDialogHost = true
      }
    }

    let assertPreCancelled: (String) -> Void = { label in
      var response: BrowserJSDialogResponse?
      runtime.dialogQueue.enqueue(kind: .alert(message: label), originHost: "127.0.0.1") {
        response = $0
      }
      XCTAssertEqual(response, .cancel, "\(label): syncActiveJSDialog で事前キャンセルされる")
      XCTAssertFalse(browser.hasActiveJSDialog, "\(label): モデルへ提示されない")
      XCTAssertTrue(browser.jsDialogHost.isHidden, "\(label): ホストビューが可視化されない")
      XCTAssertNil(runtime.dialogQueue.current)
    }

    browser.setPeeking(true, animated: false)
    assertPreCancelled("めくり中")
    browser.setPeeking(false, animated: false)

    window.isKey = false
    assertPreCancelled("非キー窓")
    window.isKey = true

    var overlayShown = true
    browser.isHostOverlayPresented = { overlayShown }
    assertPreCancelled("前面オーバーレイ表示中")
    overlayShown = false

    window.makeFirstResponder(hosted.underlay)
    assertPreCancelled("ブラウザ非焦点")
    browser.focusBrowser()

    browser.setMode(.closed, animated: false)
    assertPreCancelled("ブラウザ閉鎖中")

    XCTAssertFalse(
      everFocusedDialogHost, "環境条件外で一度も jsDialogHost へ firstResponder を移さない")
  }

  /// ウィンドウ縮小リサイズで横並びサイドバーが狭幅オーバーレイへ遷移したとき、
  /// 既存ダイアログを自動キャンセルし、同期窓で 1 件目に応答しても 2 件目を新規提示・フォーカスしないことを守る。
  func testResizeToNarrowSidebarOverlayCancelsJSDialogsAndBlocksQueuedSecondDialog() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/dlg": "<!doctype html><body><p>dlg</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/dlg"))
    let runtime = try XCTUnwrap(browser.session.activeRuntime)
    XCTAssertTrue(browser.isSidebarOpen && !browser.isSidebarOverlay, "前提: 横並びサイドバー開放中")

    // 1. 同期窓（非同期キャンセル前）に 1 件目へ応答しても下層 .sidebarOverlay 検知で 2 件目を事前キャンセル。
    var secondResponse: BrowserJSDialogResponse?
    runtime.dialogQueue.enqueue(kind: .alert(message: "first"), originHost: "127.0.0.1") { _ in }
    runtime.dialogQueue.enqueue(
      kind: .prompt(message: "second", defaultText: "x"), originHost: "127.0.0.1"
    ) { secondResponse = $0 }
    XCTAssertTrue(browser.hasActiveJSDialog)
    XCTAssertTrue(browser.dialogModel.canFocusPrompt())

    browser.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
    browser.layoutSubtreeIfNeeded()
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 520pt 未満へ縮小して狭幅オーバーレイへ変化")
    XCTAssertFalse(browser.dialogModel.canFocusPrompt(), "下層が狭幅オーバーレイなら prompt フォーカス不可")
    browser.dialogModel.confirmCurrent()
    XCTAssertEqual(secondResponse, .cancel, "下層遮蔽時は 2 件目を提示せず事前キャンセルする")
    XCTAssertFalse(browser.hasActiveJSDialog)
    XCTAssertTrue(browser.jsDialogHost.isHidden)

    // 2. 横並びへ戻して再提示→縮小リサイズで、既存の 1 件目自体が自動キャンセルされる。
    browser.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
    browser.layoutSubtreeIfNeeded()
    XCTAssertFalse(browser.isSidebarOverlay)
    var resizedResponse: BrowserJSDialogResponse?
    runtime.dialogQueue.enqueue(kind: .alert(message: "resize-cancel"), originHost: "127.0.0.1") {
      resizedResponse = $0
    }
    XCTAssertTrue(browser.hasActiveJSDialog)
    browser.frame = NSRect(x: 0, y: 0, width: 420, height: 600)
    browser.layoutSubtreeIfNeeded()
    pumpMain(
      until: { resizedResponse == .cancel && !browser.hasActiveJSDialog }, timeout: 5,
      "縮小リサイズによる狭幅オーバーレイ変化で既存 JS ダイアログがキャンセルされる")
    XCTAssertTrue(browser.jsDialogHost.isHidden)
    XCTAssertTrue(window.firstResponder === browser)
  }

  /// JS ダイアログ見出しの発信元ホスト部が先頭省略（`.head`）され、長いサブドメインでも
  /// 末尾の登録ドメインと非既定ポートが視認できることを狭幅レンダリング差分で守る。
  func testJSDialogTitleHeadTruncatesLongSubdomainToPreserveRegistrableDomain() throws {
    for language in [Language.ja, Language.en] {
      let loc = LocalizationStore(language: language)
      let model = BrowserJSDialogOverlayModel()
      let host = BrowserJSDialogHost(
        rootView: BrowserJSDialogOverlay(model: model, localization: loc))
      host.frame = NSRect(x: 0, y: 0, width: 320, height: 220)

      let evilHost = "accounts.google.com.session-verification-very-long-prefix.evil.example:8443"
      let altPrefixHost =
        "zzzzzzzz.yyyyyy.com.session-verification-very-long-prefix.evil.example:8443"
      let goodHost = "accounts.google.com.session-verification-very-long-prefix.good.example:8443"
      model.present(
        BrowserJSDialogPresentation(
          id: UUID(), kind: .prompt(message: "m", defaultText: ""),
          originHost: evilHost, showsSuppressOption: false))
      let evilRep = try renderDialogSnapshot(host)
      let evilRepAgain = try renderDialogSnapshot(host)

      model.present(
        BrowserJSDialogPresentation(
          id: UUID(), kind: .prompt(message: "m", defaultText: ""),
          originHost: altPrefixHost, showsSuppressOption: false))
      let altPrefixRep = try renderDialogSnapshot(host)

      model.present(
        BrowserJSDialogPresentation(
          id: UUID(), kind: .prompt(message: "m", defaultText: ""),
          originHost: goodHost, showsSuppressOption: false))
      let goodRep = try renderDialogSnapshot(host)

      XCTAssertFalse(bitmapDiffers(evilRep, evilRepAgain), "\(language): 同一状態の再描画は決定的")
      XCTAssertFalse(
        bitmapDiffers(evilRep, altPrefixRep),
        "\(language): 先頭サブドメインのみの差分は省略域に収まり描画へ現れない（.head 省略）")
      XCTAssertTrue(
        bitmapDiffers(evilRep, goodRep),
        "\(language): 先頭省略（.head）により末尾の登録ドメイン差分が描画に現れる")
    }
  }

  /// ダウンロード一覧・進行中カード／バッジ・完了消去・開始／完了／失敗トーストが
  /// アクティブプロファイル単位へ隔離され、別プロファイルへ一切漏れないことを守る。
  func testDownloadsUIAndToastsAreScopedToActiveProfile() throws {
    let disconnectServer = try LocalLoopbackHTTPServer(responses: [
      "/cut": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"a-cut.bin\"")],
        head: Data("cut".utf8), totalLength: 1024 * 1024)
    ])
    let server = try LocalLoopbackHTTPServer(responses: [
      "/a-done": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"a-done.txt\"")],
        body: Data("a".utf8)),
      "/a-hold": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"a-hold.bin\"")],
        head: Data("hold".utf8), totalLength: 1024 * 1024),
      "/b-done": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"b-done.txt\"")],
        body: Data("b".utf8)),
    ])
    defer {
      disconnectServer.stop()
      server.stop()
    }

    let hosted = hostBrowser()
    let browser = hosted.browser
    let session = browser.session
    let manager = session.downloadManager
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(true)

    let profileA = try XCTUnwrap(session.activeProfileId)
    let spaceA = try XCTUnwrap(session.store.activeSpace)
    let selectionA: BrowserActiveSpaceSelection = spaceA.kind == .local ? .local : .free(spaceA.id)
    let profileB = try XCTUnwrap(
      session.store.createProfile(name: "WorkB", color: .blue, mcpAllowed: false, now: Date())
        .value)
    let spaceB = try XCTUnwrap(
      session.createFreeSpace(name: "SpaceB", icon: .globe, profileId: profileB.id))

    // 1. プロファイル A で完了 1 件・進行中 2 件（うち 1 件は後で別プロファイル表示中に切断失敗させる）。
    let tabA = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtimeA = try XCTUnwrap(session.ensureRuntime(for: tabA))
    runtimeA.load(server.url(for: "/a-done"))
    pumpMain(
      until: { manager.items(for: profileA).contains { $0.filename == "a-done.txt" && $0.state == .completed } },
      timeout: 8, "プロファイル A の完了ダウンロード")
    XCTAssertTrue(browser.toastModel.message?.contains("a-done.txt") == true, "アクティブプロファイルの完了はトースト表示")

    let holdTabA = try XCTUnwrap(session.openTab(url: nil, activate: false))
    let holdRuntimeA = try XCTUnwrap(session.ensureRuntime(for: holdTabA))
    holdRuntimeA.load(server.url(for: "/a-hold"))
    let cutTabA = try XCTUnwrap(session.openTab(url: nil, activate: false))
    let cutRuntimeA = try XCTUnwrap(session.ensureRuntime(for: cutTabA))
    cutRuntimeA.load(disconnectServer.url(for: "/cut"))
    pumpMain(
      until: { manager.activeDownloads(for: profileA).count == 2 }, timeout: 8,
      "プロファイル A で 2 件が進行中になる")

    // 2. プロファイル B のスペースへ切替 → 参照 API はすべて空、A 側で開始／完了／失敗しても B へトーストを出さない。
    XCTAssertTrue(session.selectSpace(.free(spaceB.id)))
    XCTAssertEqual(session.activeProfileId, profileB.id)
    XCTAssertTrue(manager.items(for: profileB.id).isEmpty)
    XCTAssertTrue(manager.activeDownloads(for: profileB.id).isEmpty)
    XCTAssertFalse(manager.hasFinishedItems(for: profileB.id))
    XCTAssertTrue(manager.items(for: nil).isEmpty)
    XCTAssertTrue(manager.activeDownloads(for: nil).isEmpty)
    XCTAssertFalse(manager.hasFinishedItems(for: nil))

    browser.toastModel.clear()
    runtimeA.load(server.url(for: "/a-done"))
    pumpMain(
      until: { manager.items(for: profileA).filter { $0.state == .completed }.count == 2 },
      timeout: 8, "裏プロファイル A の追加完了")
    XCTAssertNil(browser.toastModel.message, "非アクティブプロファイルの開始・完了ではトーストを出さない")

    disconnectServer.stop()
    pumpMain(
      until: {
        manager.items(for: profileA).contains {
          if case .failed = $0.state { return $0.filename == "a-cut.bin" }
          return false
        }
      }, timeout: 8, "裏プロファイル A の切断失敗")
    XCTAssertNil(browser.toastModel.message, "非アクティブプロファイルの失敗でもトーストを出さない")

    // 3. プロファイル B で 1 件完了 → トースト表示後、onClearCompleted() はプロファイル B の完了分だけを消す。
    let tabB = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtimeB = try XCTUnwrap(session.ensureRuntime(for: tabB))
    runtimeB.load(server.url(for: "/b-done"))
    pumpMain(
      until: { manager.items(for: profileB.id).contains { $0.filename == "b-done.txt" && $0.state == .completed } },
      timeout: 8, "プロファイル B の完了ダウンロード")
    XCTAssertTrue(browser.toastModel.message?.contains("b-done.txt") == true)
    XCTAssertTrue(manager.hasFinishedItems(for: profileB.id))

    browser.openPopover(.downloads)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.popoverModel.downloadsActions.onClearCompleted()
    XCTAssertTrue(manager.items(for: profileB.id).isEmpty, "アクティブプロファイル B の完了項目のみ消去")
    XCTAssertEqual(
      manager.items(for: profileA).count, 4,
      "他プロファイル A の完了・失敗・進行中項目は clearCompleted で消えない")
    XCTAssertEqual(manager.activeDownloads(for: profileA).count, 1)

    // 4. スペース A へ戻すと A 側の進行中・完了項目が再びアクティブ対象になる。
    XCTAssertTrue(session.selectSpace(selectionA))
    XCTAssertEqual(session.activeProfileId, profileA)
    XCTAssertEqual(manager.activeDownloads(for: session.activeProfileId).count, 1)
    XCTAssertTrue(manager.hasFinishedItems(for: session.activeProfileId))
  }

  private func renderDialogSnapshot(_ host: BrowserJSDialogHost) throws -> NSBitmapImageRep {
    host.layoutSubtreeIfNeeded()
    let width = Int(host.bounds.width)
    let height = Int(host.bounds.height)
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: width * 4, bitsPerPixel: 32))
    rep.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  private func bitmapDiffers(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Bool {
    let width = min(lhs.pixelsWide, rhs.pixelsWide)
    let height = min(lhs.pixelsHigh, rhs.pixelsHigh)
    guard let lBase = lhs.bitmapData, let rBase = rhs.bitmapData else { return false }
    for y in 0..<height {
      let lRow = UnsafeRawPointer(lBase.advanced(by: y * lhs.bytesPerRow))
      let rRow = UnsafeRawPointer(rBase.advanced(by: y * rhs.bytesPerRow))
      for x in 0..<width
      where lRow.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
        != rRow.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
      {
        return true
      }
    }
    return false
  }
}
