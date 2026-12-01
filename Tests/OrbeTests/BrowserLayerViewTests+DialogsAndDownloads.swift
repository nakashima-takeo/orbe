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
    XCTAssertTrue(commands.isEmpty, "prompt テキスト入力中の ⌘⇧←/→ でタブ切替を発火しない")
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
          originHost: goodHost, showsSuppressOption: false))
      let goodRep = try renderDialogSnapshot(host)

      XCTAssertFalse(bitmapDiffers(evilRep, evilRepAgain), "\(language): 同一状態の再描画は決定的")
      XCTAssertTrue(
        bitmapDiffers(evilRep, goodRep),
        "\(language): 先頭省略（.head）により末尾の登録ドメイン差分が描画に現れる")
    }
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
