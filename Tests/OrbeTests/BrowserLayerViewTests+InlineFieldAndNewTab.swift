import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 新タブ画面背景余白への実クリック焦点到達、非空タブの非掃除、`session.openTab` 非フォーカス、
/// 非変換 `Esc` 取消、ツールバー URL 編集中における新タブ `focusToken` の非奪取、および
/// `BrowserInlineTextField` の編集中 `focusToken` 非破棄・非表示ゴースト焦点ガードを守る。
extension BrowserLayerViewTests {
  /// `BrowserNewTabView` の背景余白への実マウスクリックが `ScrollView` に遮られず `onTapBackground` へ届き、
  /// 非フォーカス右シートからでも新タブ入力欄編集中からでもブラウザ層へ焦点が移る。
  func testNewTabBackgroundClickReachesOnTapBackgroundFromUnderlayAndNewTabEditing() throws {
    // 1. 単体 BrowserNewTabView（BrowserLayerView.mouseDown フォールバックなし）の余白実クリックが
    //    ScrollView に遮られず actions.onTapBackground へ直接到達する。
    let probeWindow = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.borderless],
      backing: .buffered, defer: false)
    probeWindow.isReleasedWhenClosed = false
    probeWindow.isKey = true
    holdUntilTestEnds(probeWindow)
    addTeardownBlock { MainActor.assumeIsolated { probeWindow.contentView = nil } }
    let actions = BrowserNewTabActions()
    var tapCount = 0
    actions.onTapBackground = { tapCount += 1 }
    let viewHost = BrowserNewTabHost(
      rootView: BrowserNewTabView(
        model: BrowserNewTabModel(), session: BrowserSession.inMemory(language: .ja),
        localization: LocalizationStore(language: .ja), fontResolver: ChromeFontResolver(),
        actions: actions))
    viewHost.frame = NSRect(x: 0, y: 0, width: 600, height: 500)
    probeWindow.contentView = viewHost
    viewHost.layoutSubtreeIfNeeded()
    placeOffscreen(probeWindow)
    flush(probeWindow)
    clickWindowPoint(NSPoint(x: 560, y: 40), in: probeWindow)
    XCTAssertEqual(
      tapCount, 1, "BrowserNewTabView 余白の実クリックが ScrollView に遮られず onTapBackground へ届く")

    // 2. 統合 BrowserLayerView: 下層 outsider 焦点中および新タブ入力欄編集中からの余白実クリックで焦点復帰。
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let outsider = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 24))
    hosted.underlay.addSubview(outsider)
    browser.setMode(.sheet, animated: false)
    placeOffscreen(window)
    flush(window)

    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertFalse(browser.focusIsInside)
    clickWindowPoint(NSPoint(x: 960, y: 60), in: window)
    XCTAssertTrue(
      window.firstResponder === browser,
      "非フォーカス右シートの新タブ画面余白クリックで focusBrowser() が成立する")

    browser.openNewTab()
    flush(window)
    pumpMain(
      until: {
        (window.firstResponder as? NSTextView)?.isDescendant(of: browser.newTabHost) == true
      }, "前提: 新タブ入力欄に焦点")
    XCTAssertTrue(browser.isEditingNewTabURL)
    clickWindowPoint(NSPoint(x: 960, y: 60), in: window)
    XCTAssertTrue(window.firstResponder === browser, "新タブ入力欄編集中も余白実クリックで browser へ戻る")
    XCTAssertFalse(browser.isEditingNewTabURL)
  }

  /// `session.openTab` 直接呼び出しでは中央入力欄へ自動フォーカスせず、非空 `TODAY` タブは
  /// クイックアクセス／復元で掃除されず、新タブ入力欄の非変換 `Esc` で `cancelNewTabURL()` が動く。
  /// またツールバー URL 欄編集中に新タブ `focusToken` が進んでも焦点を奪われない。
  func testNewTabDirectOpenCancelEscNonEmptyProtectionAndToolbarEditingPrecedence() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let free = try XCTUnwrap(session.store.freeSpaces.first)
    XCTAssertTrue(session.selectSpace(.free(free.id)))
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": "<title>A</title><p>a</p>",
      "/b": "<title>B</title><p>b</p>",
      "/c": "<title>C</title><p>c</p>",
    ])
    defer { server.stop() }

    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    // 1. 対の肯定: openNewTab() は flush + nextTurn 時点で新タブ入力欄に焦点を当てる。
    browser.openNewTab()
    flush(window)
    nextTurn()
    XCTAssertTrue(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.newTabHost) == true,
      "対の肯定: openNewTab() は flush + nextTurn で新タブ入力欄に焦点")

    // 非変換 Esc で cancelNewTabURL() が動き、browser 自身へ焦点が戻る。
    let esc = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
      isARepeat: false, keyCode: 53)!
    deliverKeyDown(esc, to: window)
    XCTAssertTrue(window.firstResponder === browser, "新タブ入力欄の非変換 Esc で browser へ戻る")

    // 2. 否定: session.openTab 直接呼び出しでは同じ flush + nextTurn 時点で自動フォーカスしない。
    _ = try XCTUnwrap(session.openTab(in: free.id, section: .today, url: nil, activate: true))
    flush(window)
    nextTurn()
    XCTAssertTrue(window.firstResponder === browser, "session.openTab 直接呼び出しは入力欄へ自動フォーカスしない")

    // 3. ツールバー URL 欄編集中は canFocusInput の !isEditingURL ガードにより新タブ focusToken で奪われない。
    let urlEditor = try beginAndFocusURLField(in: hosted)
    browser.newTabModel.focusToken &+= 1
    flush(window)
    nextTurn()
    XCTAssertTrue(browser.isEditingURL)
    XCTAssertTrue(
      window.firstResponder === urlEditor,
      "ツールバー URL 欄編集確定後に新タブ focusToken が進んでも焦点を奪わない")
    browser.cancelURLEditing()

    // 4. 非空 TODAY タブはクイックアクセス選択・最近閉じたタブ復元のいずれでも掃除しない。
    let fav = try XCTUnwrap(
      session.openTab(in: free.id, section: .favorite, url: server.url(for: "/a"), activate: false))
    let closedSeed = try XCTUnwrap(
      session.openTab(in: free.id, section: .today, url: server.url(for: "/b"), activate: false))
    XCTAssertTrue(session.closeTab(closedSeed.id, recordClosed: true))
    let closedItem = try XCTUnwrap(session.store.reopenableClosedTabs().first)
    let nonEmptyToday = try XCTUnwrap(
      session.openTab(in: free.id, section: .today, url: server.url(for: "/c"), activate: true))

    browser.newTabActions.onSelectQuickAccess(fav.id)
    XCTAssertNotNil(session.store.tab(id: nonEmptyToday.id), "非空 TODAY はクイックアクセスで掃除しない")
    XCTAssertTrue(session.selectTab(nonEmptyToday.id))
    browser.newTabActions.onReopenClosedTab(closedItem.id)
    XCTAssertNotNil(session.store.tab(id: nonEmptyToday.id), "非空 TODAY は復元でも掃除しない")
  }

  /// `BrowserInlineTextField` は編集中に `focusToken` が進んでも `onBlur` を誤発火せず
  /// 編集中テキストと IME を上書きしない。また祖先が非表示（`isHidden = true`）のときは
  /// `focusToken` が進んでもゴースト焦点を奪わない（対の可視時テスト付き）。
  func testInlineTextFieldTokenUpdateWhileEditingAndHiddenGhostFocusGuard() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()

    let model = TokenProbeModel()
    var blurCount = 0
    let fieldHost = NSHostingView(
      rootView: TokenInlineFieldProbeView(model: model, onBlur: { blurCount += 1 }))
    fieldHost.frame = NSRect(x: 0, y: 0, width: 200, height: 30)
    hosted.underlay.addSubview(fieldHost)
    fieldHost.layoutSubtreeIfNeeded()

    // 1. 対の肯定: 可視状態で focusToken を進めると flush + nextTurn 時点で焦点を取る。
    model.focusToken += 1
    flush(window)
    nextTurn()
    let editor = try XCTUnwrap(
      window.firstResponder as? NSTextView,
      "対の肯定: 可視時の focusToken 更新は flush + nextTurn で焦点を取る")
    XCTAssertTrue(editor.isDescendant(of: fieldHost))

    // 2. 編集中に外部モデル変更＋focusToken 連続更新が入っても onBlur 非発火・テキスト維持・全選択。
    replaceAll("editing-value", in: editor)
    model.text = "external-override"
    model.focusToken += 1
    flush(window)
    nextTurn()
    model.focusToken += 1
    flush(window)
    nextTurn()
    XCTAssertEqual(blurCount, 0, "編集中に focusToken が進んでも onBlur を誤発火しない")
    XCTAssertTrue(window.firstResponder === editor, "編集中 field editor の焦点を維持する")
    XCTAssertEqual(editor.string, "editing-value", "編集中テキストを外部値で上書きしない")
    XCTAssertEqual(editor.selectedRange().length, "editing-value".utf16.count, "全選択が適用される")

    // 3. 否定: 非表示（isHidden = true）のときは focusToken が進んでも焦点を奪わない。
    XCTAssertTrue(window.makeFirstResponder(browser))
    fieldHost.isHidden = true
    model.focusToken += 1
    flush(window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === browser,
      "非表示フィールドの focusToken 更新では !isHiddenOrHasHiddenAncestor によりゴースト焦点を奪わない")
  }

  /// 単体 `BrowserInlineTextField` は隣接キービューがあっても実 `Tab` / `Shift+Tab` を消費し、
  /// `onBlur` を誤発火せず焦点と編集中テキストを維持する。
  func testInlineTextFieldConsumesTabAndBacktabWithoutBlurOrFocusEscape() throws {
    let hosted = hostBrowser()
    let window = hosted.window
    window.autorecalculatesKeyViewLoop = true

    let model = TokenProbeModel()
    var blurCount = 0
    let fieldHost = NSHostingView(
      rootView: TokenInlineFieldProbeView(model: model, onBlur: { blurCount += 1 }))
    fieldHost.frame = NSRect(x: 20, y: 20, width: 200, height: 30)
    let neighbor = NSTextField(frame: NSRect(x: 240, y: 20, width: 120, height: 24))
    hosted.underlay.addSubview(fieldHost)
    hosted.underlay.addSubview(neighbor)
    hosted.stage.layoutSubtreeIfNeeded()
    window.recalculateKeyViewLoop()

    let field = try XCTUnwrap(findPopoverTextField(in: fieldHost))
    XCTAssertNotNil(field.nextValidKeyView, "前提: 再計算後の前方キービュー辺が存在する")
    XCTAssertNotNil(field.previousValidKeyView, "前提: 再計算後の後方キービュー辺が存在する")
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    replaceAll("draft-url", in: editor)

    deliverKeyDown(plainKey("\t", keyCode: 48, in: window), to: window)
    XCTAssertEqual(blurCount, 0, "Tab で onBlur が発火しない")
    XCTAssertTrue(window.firstResponder === editor, "Tab で隣接キービューへ逃げない")
    XCTAssertEqual(editor.string, "draft-url", "Tab で編集中テキストを壊さない")

    deliverKeyDown(plainKey("\u{19}", keyCode: 48, flags: [.shift], in: window), to: window)
    XCTAssertEqual(blurCount, 0, "Shift+Tab で onBlur が発火しない")
    XCTAssertTrue(window.firstResponder === editor, "Shift+Tab で隣接キービューへ逃げない")
    XCTAssertEqual(editor.string, "draft-url", "Shift+Tab で編集中テキストを壊さない")
  }

  /// `BrowserInlineTextField` の `clearOnCommit: true` が、受理時のみ `field`/`editor`/`model` を即時クリアし、
  /// 却下時は維持しつつ双方で `endedExplicitly` を戻して次回フォーカス離脱時の `onBlur` を保つことを守る。
  func testInlineTextFieldClearOnCommitClearsOnlyWhenAcceptedAndPreservesBlur() throws {
    let hosted = hostBrowser()
    let window = hosted.window
    let model = TokenProbeModel()
    var acceptCommit = false
    var committed: [String] = []
    var blurCount = 0
    let fieldHost = NSHostingView(
      rootView: TokenInlineFieldProbeView(
        model: model, clearOnCommit: true,
        onCommit: { value in
          committed.append(value)
          return acceptCommit
        },
        onBlur: { blurCount += 1 }))
    fieldHost.frame = NSRect(x: 20, y: 20, width: 200, height: 30)
    let outsider = NSTextField(frame: NSRect(x: 240, y: 20, width: 120, height: 24))
    hosted.underlay.addSubview(fieldHost)
    hosted.underlay.addSubview(outsider)
    hosted.stage.layoutSubtreeIfNeeded()

    let field = try XCTUnwrap(findPopoverTextField(in: fieldHost))
    let ret = plainKey("\r", keyCode: 36, in: window)

    XCTAssertTrue(window.makeFirstResponder(field))
    let editor1 = try XCTUnwrap(window.firstResponder as? NSTextView)
    replaceAll("bad", in: editor1)
    deliverKeyDown(ret, to: window)
    XCTAssertEqual(editor1.string, "bad", "onCommit 却下時は編集中テキストを維持する")
    XCTAssertEqual(field.stringValue, "bad")
    XCTAssertEqual(model.text, "bad")
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertEqual(blurCount, 1, "却下後に他所へ移ると onBlur が発火する")

    XCTAssertTrue(window.makeFirstResponder(field))
    let editor2 = try XCTUnwrap(window.firstResponder as? NSTextView)
    replaceAll("1 + 2", in: editor2)
    acceptCommit = true
    deliverKeyDown(ret, to: window)
    XCTAssertEqual(committed, ["bad", "1 + 2"])
    XCTAssertEqual(editor2.string, "", "clearOnCommit: true かつ受理時は即時クリアされる")
    XCTAssertEqual(field.stringValue, "")
    XCTAssertEqual(model.text, "")
    XCTAssertTrue(window.firstResponder === editor2, "クリア後も編集を継続できる")
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertEqual(blurCount, 2, "クリア後も endedExplicitly が戻り次回離脱で onBlur が発火する")
  }

  /// ツールバー URL 欄編集中に新タブ中央 URL ボックスの左アイコン部・上余白を実クリックすると、
  /// ツールバー編集を終了し焦点落下なしで新タブ中央 URL 入力欄へ焦点が移る。
  func testNewTabInputBoxIconAndPaddingClickTransfersFocusFromToolbarURLEditing() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    var focusDrops: [String] = []
    window.onFirstResponderChange = { responder in
      let focused = window.isKeyWindow && browser.focusIsInside
      browser.setFocused(focused)
      if !focused { focusDrops.append(String(describing: responder)) }
    }
    browser.setMode(.sheet, animated: false)
    placeOffscreen(window)
    flush(window)

    let field = try XCTUnwrap(findPopoverTextField(in: browser.newTabHost))
    let fieldRect = field.convert(field.bounds, to: nil)
    XCTAssertLessThan(
      fieldRect.height, Theme.Layout.browserNewTabInputHeight - 10,
      "前提: NSTextField の上下にクリック余白が存在する")

    let clickPoints: [(point: NSPoint, label: String)] = [
      (NSPoint(x: fieldRect.minX - 16, y: fieldRect.midY), "左アイコン部"),
      (NSPoint(x: fieldRect.midX, y: fieldRect.maxY + 8), "上余白"),
    ]
    for item in clickPoints {
      _ = try beginAndFocusURLField(in: hosted)
      XCTAssertTrue(browser.isEditingURL)
      focusDrops.removeAll()

      clickWindowPoint(item.point, in: window)
      flush(window)
      nextTurn()
      XCTAssertFalse(browser.isEditingURL, "\(item.label) クリックでツールバー URL 編集が終了する")
      XCTAssertTrue(
        (window.firstResponder as? NSTextView)?.isDescendant(of: browser.newTabHost) == true,
        "\(item.label) クリックで新タブ中央 URL 入力欄へ焦点が移る")
      XCTAssertTrue(browser.newTabModel.isInputFocused)
      XCTAssertEqual(focusDrops, [], "\(item.label) クリック途中で NSWindow へ焦点落下しない")
    }
  }

  /// 非フォーカス右シートからの `openNewTab()`（成功時・`session.openTab` 失敗時）および
  /// 新タブ中央 URL ボックスクリック（`onTapInputBox`）は、いずれも同一ターンで同期
  /// `focusBrowser()` し、下層へ焦点を残さない。
  func testOpenNewTabFromUnfocusedSheetFocusesBrowserSynchronously() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let outsider = NSTextField(frame: NSRect(x: 20, y: 20, width: 100, height: 24))
    hosted.underlay.addSubview(outsider)
    browser.setMode(.sheet, animated: false)

    // 1. openNewTab() 成功経路: 同一ターンで同期 focusBrowser()、次ターンで新タブ中央入力欄へ焦点。
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertFalse(browser.focusIsInside, "前提: 下層に焦点")
    browser.sidebarActions.onOpenNewTab()
    XCTAssertTrue(window.firstResponder === browser, "openNewTab() 直後に同期でブラウザへ焦点を移す")
    XCTAssertTrue(browser.focusIsInside)
    flush(window)
    nextTurn()
    XCTAssertTrue(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.newTabHost) == true,
      "次ターンで新タブ中央入力欄へ焦点が移る")

    // 2. 新タブ中央 URL ボックスのアイコン・余白クリック（onTapInputBox）: 同一ターンで同期 focusBrowser()。
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertFalse(browser.focusIsInside, "前提: 下層に焦点")
    XCTAssertFalse(browser.newTabModel.isInputFocused, "前提: 新タブ入力欄は非フォーカス")
    browser.newTabActions.onTapInputBox()
    XCTAssertTrue(
      window.firstResponder === browser,
      "非フォーカス右シートからの onTapInputBox() で同一ターンにブラウザへ焦点を移す")
    XCTAssertTrue(browser.focusIsInside)
    flush(window)
    nextTurn()
    XCTAssertTrue(
      (window.firstResponder as? NSTextView)?.isDescendant(of: browser.newTabHost) == true,
      "次ターンで新タブ中央入力欄へ焦点が移る")

    // 3. session.openTab 失敗経路（activeSpace == nil）でも同一ターンで同期 focusBrowser() する。
    let wsId = try XCTUnwrap(session.store.currentWorkspaceId)
    XCTAssertTrue(session.selectSpace(.local))
    session.removeLocalSpace(for: wsId)
    XCTAssertNil(session.store.activeSpace, "前提: activeSpace == nil で session.openTab が失敗する")
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertFalse(browser.focusIsInside, "前提: 下層に焦点")
    browser.sidebarActions.onOpenNewTab()
    XCTAssertNil(session.store.activeTab, "activeSpace == nil のため新規タブは作成されない")
    XCTAssertTrue(
      window.firstResponder === browser,
      "session.openTab 失敗時も同一ターンで同期 focusBrowser() し下層へ焦点を残さない")
    XCTAssertTrue(browser.focusIsInside)
  }
}

@Observable private final class TokenProbeModel {
  var text = ""
  var focusToken = 0
}

private struct TokenInlineFieldProbeView: View {
  @Bindable var model: TokenProbeModel
  var clearOnCommit = false
  var onCommit: (String) -> Bool = { _ in true }
  let onBlur: () -> Void

  var body: some View {
    BrowserInlineTextField(
      text: $model.text,
      placeholder: "probe",
      focusToken: model.focusToken,
      selectAllOnFocus: true,
      clearOnCommit: clearOnCommit,
      onCommit: onCommit,
      onCancel: {},
      onBlur: onBlur)
  }
}
