import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の Apple Handoff 6 経路同期（key 得失・モード変更・めくり・overlay・
/// 確定済みページ／タイトル／ローカル HTML／案内カード変化・停止時 invalidate）、
/// 右シート＋端末焦点中および `mcpAllowed == false` プロファイルでの公開維持、
/// `yieldBrowserToUnderlay`・暫定遷移中出典・タブ／スペース／workspace／プロファイル切替を守る。
extension WindowControllerBrowserTests {
  @MainActor
  func testAppleHandoffSyncsAcrossKeyOverlayPeekModeCommittedPageAndStop() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/local": "<!doctype html><title>Local</title><p>hi</p>"
    ])
    defer { server.stop() }

    let (window, wc) = try makeAppleHandoffController(caseName: "apple-handoff", workspaceCount: 1)
    let publisher = try XCTUnwrap(wc.browserHandoffPublisher as? BrowserHandoffPublisherFake)
    window.isKey = true

    // 1. ローカル HTML（架空の公開 baseURL 付き）と 127.0.0.1 は Handoff 公開しない。
    wc.setBrowserMode(.sheet, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.loadHTMLString(
      "<p>local</p>", baseURL: URL(string: "https://docs.orbe.dev/fake-local"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "ローカル HTML 読込完了")
    XCTAssertNil(publisher.currentPayload, "isLocalHTML == true は公開しない")

    wc.browserView.load(server.url(for: "/local"))
    pumpMain(until: { finishes >= 2 }, timeout: 5, "127.0.0.1 読込完了")
    XCTAssertNil(publisher.currentPayload, "127.0.0.1 はローカル専用ホストとして除外")

    // 2. 公開 HTTP(S) の確定済みページ → 右シート表示中は端末へ焦点が移っても公開し続ける。
    let runtime = try XCTUnwrap(wc.browserSession.activeRuntime)
    let publicURL = URL(string: "https://docs.orbe.dev/browser/routing")!
    runtime.committedPage = BrowserTabRuntime.CommittedPage(url: publicURL, isLocalHTML: false)
    runtime.title = "Routing Spec"
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertEqual(
      publisher.currentPayload,
      BrowserHandoffActivityPayload(url: publicURL, title: "Routing Spec"))

    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    XCTAssertTrue(window.makeFirstResponder(termSurface))
    XCTAssertFalse(wc.browserView.focusIsInside)
    XCTAssertEqual(
      publisher.currentPayload?.url, publicURL, "右シート表示中は端末焦点中でも Handoff 公開を維持")

    // 3. タイトル更新・URL 変化・オーバーレイ・めくり・key 喪失・案内カード・モード閉鎖・stop の全経路を検証。
    assertHandoffWithdrawAndRestorePaths(
      wc: wc, window: window, runtime: runtime, publisher: publisher, publicURL: publicURL)
  }

  /// 単一出典（暫定遷移・未到達 URL を漏らさない）、`mcpAllowed == false` での公開維持、
  /// タブ／スペース／workspace／プロファイル切替、および `yieldBrowserToUnderlay` 経路を守る。
  @MainActor
  func testAppleHandoffTracksSingleSourcePrivateProfileSpaceWorkspaceAndUnderlay() throws {
    let (window, wc) = try makeAppleHandoffController(
      caseName: "apple-handoff-routes", workspaceCount: 2)
    let publisher = try XCTUnwrap(wc.browserHandoffPublisher as? BrowserHandoffPublisherFake)
    window.isKey = true
    wc.setBrowserMode(.sheet, animated: false)

    // 1. 未到達 URL（lastRequestedURL のみ・committedPage == nil）は公開しない（単一出典契約）。
    let hanging = try HangingLoopbackServer()
    defer { hanging.stop() }
    let publicURL = URL(string: "https://docs.orbe.dev/browser/core")!
    let provisionalTab = try XCTUnwrap(wc.browserSession.openTab(url: nil, activate: true))
    let runtime = try XCTUnwrap(wc.browserSession.ensureRuntime(for: provisionalTab))
    wc.browserView.mountRuntime(runtime)
    runtime.lastRequestedURL = publicURL
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertNil(publisher.currentPayload, "未確定の lastRequestedURL は Handoff へ公開しない")

    // 確定済みページ A 表示中に別 URL への暫定遷移を掛けても、確定前は A を維持する。
    runtime.committedPage = BrowserTabRuntime.CommittedPage(url: publicURL, isLocalHTML: false)
    runtime.title = "Core"
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL)
    runtime.load(URL(string: "http://127.0.0.1:\(hanging.port)/hang")!)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "暫定遷移中は確定済みページを維持する")

    // 2. タブ切替（空タブ→取り下げ、公開タブ→復帰）とローカルスペースでの workspace 切替追従。
    let emptyTab = try XCTUnwrap(wc.browserSession.openTab(url: nil, activate: true))
    XCTAssertNil(publisher.currentPayload, "空タブ切替で取り下げる")
    XCTAssertTrue(wc.browserSession.selectTab(provisionalTab.id))
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "公開タブ復帰で再公開")
    _ = wc.browserSession.closeTab(emptyTab.id, recordClosed: false)

    wc.switchWorkspace(to: 1)
    XCTAssertNil(publisher.currentPayload, "ローカルスペース表示中の workspace 切替で切替先へ追従し取り下げる")
    wc.switchWorkspace(to: 0)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL)

    // 3. mcpAllowed == false（personal）自由スペースでの公開維持・workspace 切替維持・プロファイル変更・underlay。
    try assertPrivateProfileSpaceProfileChangeAndUnderlay(
      wc: wc, publisher: publisher, publicURL: publicURL)
  }

  @MainActor
  private func makeAppleHandoffController(caseName: String, workspaceCount: Int) throws -> (
    OrbeWindowFake, WindowController
  ) {
    var workspaces: [WorkspaceState] = []
    for index in 0..<workspaceCount {
      let dir = TestScratch.caseDir.appendingPathComponent(
        "\(caseName)-\(index)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      workspaces.append(
        WorkspaceState(
          name: "ws-\(index)", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)]))
    }
    let window = OrbeWindowFake()
    let wc = try restore(workspaces, window: window)
    return (window, wc)
  }

  @MainActor
  private func assertHandoffWithdrawAndRestorePaths(
    wc: WindowController, window: OrbeWindowFake, runtime: BrowserTabRuntime,
    publisher: BrowserHandoffPublisherFake, publicURL: URL
  ) {
    // 同一 URL でのタイトル更新および URL 変化を即座に同期する。
    runtime.title = "Routing Spec v2"
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertEqual(
      publisher.currentPayload,
      BrowserHandoffActivityPayload(url: publicURL, title: "Routing Spec v2"),
      "タイトル更新を Handoff へ反映する")
    let nextURL = URL(string: "https://docs.orbe.dev/browser/routing#handoff")!
    runtime.committedPage = BrowserTabRuntime.CommittedPage(url: nextURL, isLocalHTML: false)
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertEqual(publisher.currentPayload?.url, nextURL, "URL 変化を Handoff へ反映する")

    // オーバーレイ表示で取り下げ、解除で復帰。
    wc.model.overlay = .help
    XCTAssertNil(publisher.currentPayload, "オーバーレイ表示中は取り下げる")
    wc.model.overlay = .none
    XCTAssertEqual(publisher.currentPayload?.url, nextURL, "オーバーレイ閉鎖で復帰")

    // ⌥ めくり中は取り下げ、めくり解除で復帰。
    let option = OptionHoldDriver(wc)
    option.hold()
    XCTAssertTrue(wc.browserPeeking)
    XCTAssertNil(publisher.currentPayload, "めくり中は取り下げる")
    option.send([])
    XCTAssertFalse(wc.browserPeeking)
    XCTAssertEqual(publisher.currentPayload?.url, nextURL, "めくり解除で復帰")

    // 窓非前面で取り下げ、前面復帰で再公開（OrbeWindowFake の本物の通知経由）。
    window.isKey = false
    XCTAssertNil(publisher.currentPayload, "窓が非前面になると取り下げる")
    window.isKey = true
    XCTAssertEqual(publisher.currentPayload?.url, nextURL, "窓の前面復帰で再公開")

    // 案内カード表示中は裏ページを Handoff へ漏らさない。
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("www.netflix.com", enabled: true))
    wc.browserView.load(URL(string: "https://www.netflix.com/watch")!)
    XCTAssertTrue(wc.browserView.isShowingHandoffCard)
    XCTAssertNil(publisher.currentPayload, "案内カード表示中は裏ページ URL を公開しない")
    wc.browserView.goBack()
    XCTAssertEqual(publisher.currentPayload?.url, nextURL, "裏ページ復帰で再公開")

    // ブラウザ閉鎖で取り下げ、再開放で復帰。
    wc.setBrowserMode(.closed, animated: false)
    XCTAssertNil(publisher.currentPayload, "ブラウザ閉鎖で取り下げる")
    wc.setBrowserMode(.full, animated: false)
    XCTAssertEqual(publisher.currentPayload?.url, nextURL, "再開放で再公開")

    // 停止時に invalidate が呼ばれ、その後に遅延通知や key 復帰が走っても再公開されない。
    let prevInvalidates = publisher.invalidateCount
    let prevHistoryCount = publisher.history.count
    wc.stopBrowserSession()
    XCTAssertEqual(publisher.invalidateCount, prevInvalidates + 1)
    XCTAssertNil(publisher.currentPayload)

    window.isKey = false
    window.isKey = true
    wc.model.overlay = .help
    wc.model.overlay = .none
    wc.browserView.syncActiveRuntimeState(runtime)
    XCTAssertNil(publisher.currentPayload, "stopBrowserSession 後は Apple Handoff を再公開しない")
    XCTAssertEqual(
      publisher.history.count, prevHistoryCount, "stop 後の同期では update せず invalidate に留める")
  }

  @MainActor
  private func assertPrivateProfileSpaceProfileChangeAndUnderlay(
    wc: WindowController, publisher: BrowserHandoffPublisherFake, publicURL: URL
  ) throws {
    let personalProfile = try XCTUnwrap(wc.browserSession.store.profiles.first { !$0.mcpAllowed })
    let workProfile = try XCTUnwrap(wc.browserSession.store.profiles.first { $0.mcpAllowed })
    let personalSpace = try XCTUnwrap(
      wc.browserSession.store.freeSpaces.first { $0.profileId == personalProfile.id })
    XCTAssertTrue(wc.browserSession.selectSpace(.free(personalSpace.id)))
    let privateTab = try XCTUnwrap(wc.browserSession.openTab(url: nil, activate: true))
    let privateRuntime = try XCTUnwrap(wc.browserSession.ensureRuntime(for: privateTab))
    wc.browserView.mountRuntime(privateRuntime)
    privateRuntime.committedPage = BrowserTabRuntime.CommittedPage(
      url: publicURL, isLocalHTML: false)
    privateRuntime.title = "Private"
    wc.browserView.syncActiveRuntimeState(privateRuntime)
    XCTAssertEqual(
      publisher.currentPayload,
      BrowserHandoffActivityPayload(url: publicURL, title: "Private"),
      "mcpAllowed == false プロファイルでも本人引き継ぎ対象として公開する")

    // 自由スペース表示中は workspace 切替でも公開を維持する。
    wc.switchWorkspace(to: 1)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "自由スペース表示中は workspace 切替で維持")

    // yieldBrowserToUnderlay: 右シート維持は公開維持、closingSheet: true および全面閉鎖は取り下げ。
    wc.yieldBrowserToUnderlay(animated: false, closingSheet: false)
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL, "右シート維持の underlay 移動では公開を保つ")

    wc.yieldBrowserToUnderlay(animated: false, closingSheet: true)
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertNil(publisher.currentPayload, "右シート閉鎖の underlay 移動で取り下げる")

    wc.setBrowserMode(.full, animated: false)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL)
    wc.yieldBrowserToUnderlay(animated: false, closingSheet: false)
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertNil(publisher.currentPayload, "全面閉鎖の underlay 移動で取り下げる")

    // setSpaceProfile でランタイム破棄・再構築されると未確定になり即座に取り下げる。
    wc.setBrowserMode(.sheet, animated: false)
    XCTAssertEqual(publisher.currentPayload?.url, publicURL)
    XCTAssertTrue(wc.browserSession.setSpaceProfile(personalSpace.id, profileId: workProfile.id))
    XCTAssertNil(publisher.currentPayload, "プロファイル変更で未確定になり取り下げる")
  }
}
