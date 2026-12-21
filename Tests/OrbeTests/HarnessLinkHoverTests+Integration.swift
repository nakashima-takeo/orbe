import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `HarnessTabHostView`・`HarnessLinkHoverController`・`GroupFacesView`・`WindowController` を通した
/// 通常ホバー（修飾キー不要）・複合リンク／隣接同一 URL リンクの単体強調・コンポーザー／更新トースト退避・
/// スクロール／`/` 補完／パレット／改名／面切替／ログ開閉／アンカー上端移動／非アクティブ／デタッチの全解除経路を守る。
extension HarnessLinkHoverTests {
  /// 実ハーネスストリーム上で通常ホバー（修飾キー不要）が指カーソル・ホバー中リンク単体の下線強調・
  /// ストリーム本文ビューポート左下への `LinkHoverOverlay` 配置へ到達し、複合リンク一体強調と
  /// 同一 URL 隣接リンク単体分離、および全解除経路（スクロール・`/` 補完・ログ開閉・画面切替・
  /// アンカー上端移動・非アクティブ・デタッチ）が即座に機能する。
  func testHarnessHostEndToEndNormalHoverIsolationAndClearPaths() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream, textView) = (fx.window, fx.host, fx.stream, fx.textView)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }

    let compositeHit = try hitRect(for: "https://example.com/composite", in: textView)
    let sameHits = allHitRects(for: "https://example.com/same", in: textView)
    XCTAssertEqual(sameHits.count, 2, "前提: 同一 URL 隣接リンクは別々の当たり矩形を持つ")
    XCTAssertNotEqual(sameHits[0].payload.id, sameHits[1].payload.id)

    // 1. 複合リンク（テキスト＋インラインコード）へ通常ホバー（修飾キーなし）。
    try sendHover(at: compositeHit.rect, in: textView, window: window)
    let overlay = try XCTUnwrap(host.linkHover)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/composite")
    XCTAssertEqual(textView.harnessLayoutManager.hoveredLinkId, compositeHit.payload.id)
    XCTAssertEqual(overlay.frame, host.linkHoverViewportRect, "コンポーザー上の本文ビューポートへ配置")
    XCTAssertGreaterThan(overlay.frame.minY, 40, "コンポーザー領域と重ならない上側矩形である")

    // 2. 同一 URL 隣接リンクの左側のみホバー → 左側 linkId だけが強調対象。
    try sendHover(at: sameHits[0].rect, in: textView, window: window)
    XCTAssertEqual(textView.harnessLayoutManager.hoveredLinkId, sameHits[0].payload.id)
    XCTAssertNotEqual(textView.harnessLayoutManager.hoveredLinkId, sameHits[1].payload.id)

    // 3. リンク外移動・右クリック・`/` 補完・ログ開閉・セッション／表示更新・非アクティブ化で即消去。
    try assertStreamClearTriggers(
      window: window, host: host, stream: stream, textView: textView,
      linkRect: compositeHit.rect)
  }

  /// 実 `WindowController`・`GroupFacesView` 経路でパレット・タブ改名・エディター切替・`⌥` 透かし・
  /// タブ切替・非表示・デタッチによる即消去および抑止中再出現拒否を守る。
  func testWindowControllerAndGroupFacesClearHarnessLinkHover() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (window, wc, faces, host, textView) = (
      fx.window, fx.controller, fx.faces, fx.host, fx.textView
    )
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect

    // パレット表示中はクリア＆再出現拒否。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNotNil(visibleHoverText(host))
    wc.showWorkspacePalette()
    XCTAssertNil(visibleHoverText(host), "前面パレットで即消去")
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "前面パレット表示中は再出現を拒否")
    wc.dismissPalette()

    // タブ改名・エディター切替・⌥ 透かし・タブ切替で即消去。
    try sendHover(at: linkRect, in: textView, window: window)
    wc.beginTabRename()
    XCTAssertNil(visibleHoverText(host), "タブ改名開始で即消去")
    wc.endTabRename()

    try sendHover(at: linkRect, in: textView, window: window)
    faces.show(.editor, animated: false)
    XCTAssertNil(visibleHoverText(host), "エディター切替で即消去")
    faces.show(.tab, animated: false)

    try sendHover(at: linkRect, in: textView, window: window)
    faces.show(.peek, animated: false)
    XCTAssertNil(visibleHoverText(host), "⌥ 透かしで即消去")
    faces.show(.tab, animated: false)

    try sendHover(at: linkRect, in: textView, window: window)
    wc.select(0)
    XCTAssertNil(visibleHoverText(host), "別タブ切替で即消去")
    wc.select(1)

    // デタッチでオーバーレイ破棄。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNotNil(host.linkHover)
    host.removeFromSuperview()
    XCTAssertNil(host.linkHover, "デタッチで LinkHoverOverlay を破棄")
  }

  /// 実 `WindowController.updateState` の更新トースト表示中かつストリーム下端が
  /// `UpdateToastView.linkHoverClearanceHeight` 未満のとき、トーストと重ならない配置へ退避する。
  func testUpdateToastClearanceRetreatsHarnessLinkHover() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (wc, host, textView) = (fx.controller, fx.host, fx.textView)

    wc.updateState.markReady(
      UpdateState.ReadyInfo(
        version: "0.28.0", notes: DesignSceneFixtures.updateSampleNotes, date: nil,
        size: 13_000_000))
    flush(fx.window)

    // 1 行コンポーザー時のストリーム領域下端（窓座標 minY）が 116pt 未満であることを確認。
    let viewportInWindow = host.convert(host.linkHoverViewportRect, to: nil)
    XCTAssertLessThan(viewportInWindow.minY, UpdateToastView.linkHoverClearanceHeight)

    let linkHit = try hitRect(for: "https://example.com/composite", in: textView)
    let bottomLeftWindowPoint = host.convert(
      NSPoint(x: host.linkHoverViewportRect.minX + 60, y: host.linkHoverViewportRect.minY + 12),
      to: nil)
    _ = host.linkHoverController.updateHover(
      owner: textView, link: linkHit.payload, windowPoint: bottomLeftWindowPoint)
    let overlay = try XCTUnwrap(host.linkHover)
    XCTAssertEqual(
      overlay.model.corner, .topLeft,
      "下端帯重なり＋トースト表示中は右下トーストを避けて左上へ退避する")
  }
}

// MARK: - Integration Helpers

extension HarnessLinkHoverTests {
  private struct WindowControllerHarnessFixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let faces: GroupFacesView
    let host: HarnessTabHostView
    let textView: HarnessInlineLinkTextView
  }

  private func makeWindowControllerHarnessFixture() throws -> WindowControllerHarnessFixture {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: workspacesFile())

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 920, height: 640))
    let wc = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        wc.finalizeHarnessForTermination()
        nextTurn()
      }
    }
    window.isKey = true

    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    harnessTab.harnessBody?.cancelResumeTask()
    let body = try XCTUnwrap(harnessTab.harnessBody)
    let host = body.hostView
    let stream = try XCTUnwrap(host.streamModel)
    let faces = harnessTab.group.view
    installSampleMarkdownPreview(into: stream)
    flush(window)

    let textView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first { $0.hasLinks })
    return WindowControllerHarnessFixture(
      window: window, controller: wc, faces: faces, host: host, textView: textView)
  }

  private struct HostedStreamFixture {
    let window: OrbeWindowFake
    let host: HarnessTabHostView
    let body: HarnessTabBody
    let stream: HarnessStreamModel
    let textView: HarnessInlineLinkTextView
  }

  private func makeHostedHarnessStreamFixture() throws -> HostedStreamFixture {
    let host = HarnessTabHostView()
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: "/Users/demo/github/orbe", hostView: host, binding: .dormant)
    let stream = HarnessStreamModel(
      body: body, actions: .none, localization: LocalizationStore(language: .ja))
    host.streamModel = stream
    installSampleMarkdownPreview(into: stream)

    let hosting = NSHostingView(
      rootView: HarnessTabScreenView(model: stream)
        .environment(\.chromeTranslucency, ChromeTranslucency())
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessLinkHover, host.linkHoverController)
    )
    host.setContent(hosting)

    let size = NSSize(width: 920, height: 640)
    host.frame = NSRect(origin: .zero, size: size)
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false))
    window.isKey = true
    window.contentView = host
    flush(window)

    let textView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first { $0.hasLinks })
    return HostedStreamFixture(
      window: window, host: host, body: body, stream: stream, textView: textView)
  }

  private func installSampleMarkdownPreview(into stream: HarnessStreamModel) {
    let markdown = """
      リンク複合テスト: [前 `code` 後](https://example.com/composite) \
      [左](https://example.com/same)[右](https://example.com/same)
      """
    let entries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "確認", shown: "確認")]),
      .thought(text: "リンクの確認手順を整理しました"),
      .message(text: markdown),
    ]
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-7", state: .idle)
    ]
    stream.previewSource = HarnessStreamModel.PreviewSource(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: ["s1": entries],
      pendingBySession: [:],
      activeGroupsByParent: [:],
      inquiries: [],
      waitsBySession: [:],
      previewNow: Date(timeIntervalSinceReferenceDate: 1_000)
    )
    stream.reloadAll()
  }

  private func assertStreamClearTriggers(
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    stream: HarnessStreamModel,
    textView: HarnessInlineLinkTextView,
    linkRect: NSRect
  ) throws {
    let resetHover: () throws -> Void = {
      try self.sendHover(at: linkRect, in: textView, window: window)
      XCTAssertNotNil(self.visibleHoverText(host))
    }

    // 1. 祖先 NSScrollView の bounds 変化で即クリア。
    try resetHover()
    let clipView = try XCTUnwrap(findEnclosingClipView(of: textView))
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clipView)
    XCTAssertNil(visibleHoverText(host), "祖先スクロール bounds 変化で即消去")

    // 2. 右クリックコンテキストメニュー要求で即クリア。
    try resetHover()
    let winPoint = textView.convert(NSPoint(x: linkRect.midX, y: linkRect.midY), to: nil)
    _ = textView.menu(for: try makeMouseEvent(.rightMouseDown, at: winPoint, in: window))
    XCTAssertNil(visibleHoverText(host), "右クリックメニュー要求で即消去")

    // 3. `/` 補完表示で即クリア＆表示中は再出現拒否。
    try resetHover()
    host.linkHoverController.setSlashPopupVisible(true)
    XCTAssertNil(visibleHoverText(host), "/ 補完表示で即消去")
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "/ 補完表示中は再出現を拒否")
    host.linkHoverController.setSlashPopupVisible(false)

    // 4. ログ展開・⌃O 全展開で即クリア。
    try resetHover()
    stream.toggleExpandAllLogs()
    XCTAssertNil(visibleHoverText(host), "⌃O 一括開閉で即消去")

    // 5. ウィンドウ非 key・アプリ非アクティブ・ビュー非表示で即クリア。
    try resetHover()
    window.isKey = false
    XCTAssertNil(visibleHoverText(host), "windowDidResignKey で即消去")
    window.isKey = true

    try resetHover()
    NotificationCenter.default.post(
      name: NSApplication.didResignActiveNotification, object: NSApp)
    XCTAssertNil(visibleHoverText(host), "appDidResignActive で即消去")

    try resetHover()
    host.isHidden = true
    XCTAssertNil(visibleHoverText(host), "host 非表示で即消去")
    host.isHidden = false
  }

  private func hitRect(for url: String, in textView: HarnessInlineLinkTextView) throws
    -> HarnessTextLayoutManager.LinkHitRect
  {
    try XCTUnwrap(allHitRects(for: url, in: textView).first)
  }

  private func allHitRects(for url: String, in textView: HarnessInlineLinkTextView)
    -> [HarnessTextLayoutManager.LinkHitRect]
  {
    guard let container = textView.textContainer else { return [] }
    return textView.harnessLayoutManager
      .linkHitRects(in: container, origin: textView.textContainerOrigin)
      .filter { $0.payload.url.absoluteString == url }
  }

  private func sendHover(
    at rect: NSRect, in textView: HarnessInlineLinkTextView, window: OrbeWindowFake
  ) throws {
    let winPoint = textView.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    window.pointer = winPoint
    textView.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: winPoint, in: window))
  }

  private func visibleHoverText(_ host: HarnessTabHostView) -> String? {
    guard let overlay = host.linkHover, !overlay.isHidden, let display = overlay.model.display
    else { return nil }
    return display.runs.map(\.text).joined()
  }

  private func findEnclosingClipView(of view: NSView) -> NSClipView? {
    var current = view.superview
    while let node = current {
      if let scroll = node as? NSScrollView {
        return scroll.contentView
      }
      current = node.superview
    }
    return nil
  }
}
