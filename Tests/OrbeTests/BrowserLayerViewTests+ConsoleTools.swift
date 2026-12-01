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
      consoleBitmapsDiffer(initialRep, afterOtherRep),
      "非アクティブプロファイルの変更でフッタ表示は変化しない")

    // 現在プロファイルを反転: syncConsoleState() 非呼出でも @Observable 購読でフッタが反転描画される。
    _ = browser.session.updateProfile(
      activeProfile.id, name: activeProfile.name, color: activeProfile.color,
      mcpAllowed: !activeProfile.mcpAllowed)
    flush(window)
    nextTurn()
    let toggledRep = try renderConsoleFooterSnapshot(browser.consoleDrawerHost)
    XCTAssertTrue(
      consoleBitmapsDiffer(initialRep, toggledRep),
      "updateProfile で現在プロファイルの mcpAllowed を反転するとフッタ表示が即座に追従する")

    // 再反転で初期描画へ完全に戻る。
    _ = browser.session.updateProfile(
      activeProfile.id, name: activeProfile.name, color: activeProfile.color,
      mcpAllowed: activeProfile.mcpAllowed)
    flush(window)
    nextTurn()
    let restoredRep = try renderConsoleFooterSnapshot(browser.consoleDrawerHost)
    XCTAssertFalse(
      consoleBitmapsDiffer(initialRep, restoredRep), "元へ戻すとフッタ描画も初期状態へ戻る")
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

  private func consoleBitmapsDiffer(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Bool {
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
