import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// タブ／スペース切替および非キー化でのポップオーバー自動閉鎖、同一タブ再マウント中のフォーム焦点保護、
/// 自由スペース編集フォームの削除プロファイルフォールバック＆対象スペース消失自動閉鎖、
/// サイドバー／新タブ 6 入口の URL 編集終了、および不発／案内カード時の戻る・進むオーバーレイ制御を守る。
extension BrowserLayerViewTests {
  /// `session.selectTab`・`session.selectSpace`・`windowDidResignKey()`（非焦点時含む）でポップオーバーが自動閉鎖し、
  /// 同一タブ再マウント中はポップオーバーフォームの焦点を奪わないこと、および自由スペース編集フォームで
  /// 選択中プロファイル削除後のフォールバック保存と対象スペース消失時の自動閉鎖を守る。
  func testPopoverClosureOnSwitchResignKeyAndSpaceFormResilience() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": "<!doctype html><title>A</title><p>a</p>",
      "/b": "<!doctype html><title>B</title><p>b</p>",
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/a"))
    let tabB = try XCTUnwrap(session.openTab(url: server.url(for: "/b"), activate: false))

    // 1. タブ切替・スペース切替・非焦点からの windowDidResignKey でポップオーバー自動閉鎖。
    browser.openPopover(.moreMenu)
    XCTAssertTrue(session.selectTab(tabB.id))
    XCTAssertFalse(browser.isPopoverOpen, "タブ切替でポップオーバーが閉じる")

    let freeSpace = try XCTUnwrap(session.store.freeSpaces.first)
    browser.openPopover(.profile)
    XCTAssertTrue(session.selectSpace(.free(freeSpace.id)))
    XCTAssertFalse(browser.isPopoverOpen, "スペース切替でポップオーバーが閉じる")

    browser.openPopover(.downloads)
    let outsider = NSTextField(frame: NSRect(x: 20, y: 20, width: 100, height: 24))
    hosted.underlay.addSubview(outsider)
    XCTAssertTrue(window.makeFirstResponder(outsider))
    XCTAssertFalse(browser.isBrowserFocused)
    browser.windowDidResignKey()
    XCTAssertFalse(browser.isPopoverOpen, "非焦点状態でも windowDidResignKey() でポップオーバーが閉じる")

    try assertSameTabRemountAndSpaceFormDeletionResilience(
      in: hosted, pageURL: server.url(for: "/a"))
  }

  private func assertSameTabRemountAndSpaceFormDeletionResilience(
    in hosted: Hosted, pageURL: URL
  ) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let victimProfile = try XCTUnwrap(
      session.createProfile(name: "TempP", color: .teal, mcpAllowed: false))
    let survivorProfile = try XCTUnwrap(
      session.store.profiles.first { $0.id != victimProfile.id })
    let editSpace = try XCTUnwrap(
      session.createFreeSpace(name: "EditMe", icon: .globe, profileId: victimProfile.id))
    XCTAssertTrue(session.selectSpace(.free(editSpace.id)))
    browser.focusBrowser()
    loadAndWait(browser, url: pageURL)
    let runtimeBefore = try XCTUnwrap(browser.mountedRuntime, "前提: 編集対象スペースに実ランタイムが生成済み")

    // 2. 編集フォーム入力中に選択中プロファイルが削除され同一タブ再マウントが走っても、
    //    フォーム焦点が奪われず、そのまま Enter 保存すると実在プロファイルへフォールバック保存できる。
    browser.sidebarActions.onOpenEditSpace(editSpace.id, false)
    let editEditor = try waitFieldEditor(
      in: browser.popoverHost, window: window, "編集フォーム入力欄に焦点")
    XCTAssertTrue(session.deleteProfile(victimProfile.id, reassigningTo: survivorProfile.id))
    let runtimeAfter = try XCTUnwrap(browser.mountedRuntime, "プロファイル削除後も同一タブが再マウントされる")
    XCTAssertTrue(runtimeAfter !== runtimeBefore, "プロファイル変更に伴い新ランタイムへ再マウントされる")
    XCTAssertTrue(browser.isPopoverOpen, "同一スペースの削除再マウントでフォームは維持される")
    XCTAssertTrue(window.firstResponder === editEditor, "同一タブ再マウントでフォーム焦点を奪わない")

    replaceAll("RenamedAfterDelete", in: editEditor)
    deliverKeyDown(plainKey("\r", keyCode: 36, in: window), to: window)
    flush(window)
    XCTAssertFalse(browser.isPopoverOpen, "フォールバックプロファイルで Enter 保存が成功して閉じる")
    XCTAssertEqual(session.store.space(id: editSpace.id)?.name, "RenamedAfterDelete")
    XCTAssertEqual(session.store.space(id: editSpace.id)?.profileId, survivorProfile.id)

    // 3. 編集対象スペース自体が削除されたら自動閉鎖し空カードを残さない。
    browser.sidebarActions.onOpenEditSpace(editSpace.id, false)
    _ = try waitFieldEditor(in: browser.popoverHost, window: window, "再オープン編集欄に焦点")
    XCTAssertTrue(session.deleteFreeSpace(editSpace.id))
    flush(window)
    nextTurn()
    XCTAssertFalse(browser.isPopoverOpen, "編集対象スペース消失時は自動でポップオーバーを閉じる")
  }

  /// サイドバーおよび新タブ画面の 6 入口がタブ切替を伴わないケースでもツールバー URL 編集を終了し
  /// 焦点落下を起こさないこと、`isEditingNewTabURL` の可視ガード、および不発 `onBack()`・
  /// 案内カード表示中の戻る/進むによる狭幅オーバーレイ開閉を守る。
  func testSidebarNewTabURLEditEndNewTabVisibilityGuardAndBackForwardOverlay() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/p1": "<!doctype html><title>P1</title><p>1</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    var focusDrops: [String] = []
    window.onFirstResponderChange = { responder in
      let focused = window.isKeyWindow && browser.focusIsInside
      browser.setFocused(focused)
      if !focused { focusDrops.append(String(describing: responder)) }
    }

    let freeSpace = try XCTUnwrap(session.store.freeSpaces.first)
    XCTAssertTrue(session.selectSpace(.free(freeSpace.id)))
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    let bgToday = try XCTUnwrap(
      session.openTab(
        in: freeSpace.id, section: .today, url: server.url(for: "/p1"), activate: false))
    let bgToday2 = try XCTUnwrap(
      session.openTab(
        in: freeSpace.id, section: .today, url: server.url(for: "/p1"), activate: false))
    let activeTab = try XCTUnwrap(
      session.openTab(
        in: freeSpace.id, section: .today, url: server.url(for: "/p1"), activate: true))
    loadAndWait(browser, url: server.url(for: "/p1"))

    // 1. タブ切替を起こさない 6 操作入口すべてで URL 編集終了＋焦点落下ゼロ。
    let actions: [(String, () -> Void)] = [
      ("背景タブ閉鎖", { browser.sidebarActions.onCloseTab(bgToday.id) }),
      ("現在タブピン留め", { browser.sidebarActions.onTabMenuAction(.pin, activeTab.id) }),
      ("背景 TODAY 一括整理", { browser.sidebarActions.onClearToday(freeSpace.id) }),
      ("現在スペース再選択", { browser.sidebarActions.onSelectSpace(.free(freeSpace.id)) }),
      ("クイックアクセス無効 ID", { browser.newTabActions.onSelectQuickAccess(UUID()) }),
      ("閉じたタブ復元無効 ID", { browser.newTabActions.onReopenClosedTab(-999) }),
    ]
    _ = bgToday2
    for (label, action) in actions {
      _ = try beginAndFocusURLField(in: hosted)
      XCTAssertTrue(browser.isEditingURL, "\(label) 前提: URL 編集中")
      focusDrops.removeAll()
      action()
      XCTAssertFalse(browser.isEditingURL, "\(label) で URL 編集を終了する")
      XCTAssertTrue(browser.focusIsInside, "\(label) 後もブラウザ内に焦点を保つ")
      XCTAssertEqual(focusDrops, [], "\(label) の途中で NSWindow へ焦点落下しない")
    }

    assertNewTabInputGuardAndBackForwardOverlay(in: hosted)
  }

  private func assertNewTabInputGuardAndBackForwardOverlay(in hosted: Hosted) {
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session

    // 2. isEditingNewTabURL の可視ガード: 遷移済みページや案内カード表示中は残留フラグでも false。
    browser.newTabModel.isInputFocused = true
    XCTAssertTrue(browser.hasNavigated)
    XCTAssertFalse(browser.isEditingNewTabURL, "遷移済みページでは isEditingNewTabURL が false")
    XCTAssertNotEqual(browser.interactionContext, .chromeTextInput(.newTab))
    browser.newTabModel.isInputFocused = false

    // 3. 履歴なし不発 onBack() および案内カード（裏なし/裏あり）×狭幅オーバーレイ。
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    hosted.stage.layoutSubtreeIfNeeded()
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.toolbar.onBack()
    XCTAssertTrue(browser.isSidebarOverlay, "戻る履歴なしの不発 onBack() は狭幅オーバーレイを維持する")
    browser.setSidebarOpen(false, focusingBrowser: false)

    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    let extURL = URL(string: "https://handoff.example/item")!
    // 裏あり案内カード: onForward() は不発維持、onBack() はカード＆オーバーレイ閉鎖＋裏 WebView 復帰。
    browser.load(extURL)
    XCTAssertTrue(browser.isShowingHandoffCard)
    browser.newTabModel.isInputFocused = true
    XCTAssertFalse(browser.isEditingNewTabURL, "案内カード表示中は isEditingNewTabURL が false")
    browser.newTabModel.isInputFocused = false

    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.toolbar.onForward()
    XCTAssertTrue(browser.isSidebarOverlay, "案内カード上の不発 onForward() は狭幅オーバーレイを維持する")
    browser.toolbar.onBack()
    XCTAssertFalse(browser.isShowingHandoffCard, "裏ページあり案内カードの onBack() はカードを閉じる")
    XCTAssertFalse(browser.isSidebarOpen, "裏ページあり案内カードの成立 onBack() は狭幅オーバーレイも閉じる")
    XCTAssertTrue(window.firstResponder === browser.webView)

    // 裏なし案内カード: onBack() も不発のため狭幅オーバーレイを維持する。
    _ = session.openTab(url: nil, activate: true)
    browser.load(extURL)
    XCTAssertTrue(browser.isShowingHandoffCard)
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.toolbar.onBack()
    XCTAssertTrue(browser.isShowingHandoffCard, "裏ページなし案内カードの onBack() はカードを閉じない")
    XCTAssertTrue(browser.isSidebarOverlay, "裏ページなし案内カードの不発 onBack() は狭幅オーバーレイを維持する")
  }
}
