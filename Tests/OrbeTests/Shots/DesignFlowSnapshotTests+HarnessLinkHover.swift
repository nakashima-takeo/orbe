import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス面の Assistant 本文 Markdown リンク通常ホバーの振る舞い flow（Dark / Light 両外観）。
/// 通常状態 → 通常リンクホバー（下線強調＋ストリーム左下チップ）→ インラインコード内包リンク（一体下線強調）→
/// 長 URL（中央省略＋実ホスト保護）→ ストリーム下端 44pt 帯の右下退避（コンポーザー非遮蔽）を実画面で撮影する。
extension DesignFlowSnapshotTests {
  func testHarnessLinkHover() throws {
    let stage = try HarnessLinkHoverFlowStage(size: NSSize(width: 920, height: 680))
    defer { stage.tearDown() }

    let dir = previewDir("flows")
    let steps: [(String, () throws -> Void)] = [
      ("default", { stage.clearHover() }),
      ("normal_link_hover", { try stage.hover(url: HarnessLinkHoverFixture.normalURL) }),
      ("inline_code_link_hover", { try stage.hover(url: HarnessLinkHoverFixture.codeLinkURL) }),
      ("long_url_hover", { try stage.hover(url: HarnessLinkHoverFixture.longURL) }),
      (
        "bottom_band_retreat",
        {
          try stage.scrollBottomLinkIntoBottomBand()
          try stage.hover(url: HarnessLinkHoverFixture.bottomURL, expectCorner: .bottomRight)
        }
      ),
    ]

    for (index, step) in steps.enumerated() {
      try step.1()
      try stage.capturePair(name: "harness_link_hover", index: index, label: step.0, dir: dir)
    }
  }
}

private enum HarnessLinkHoverFixture {
  static let normalURL = "https://docs.anthropic.com/en/api/overview"
  static let codeLinkURL = "https://github.com/nakashima-takeo/orbe/pull/685"
  static let longURL =
    "https://github.com/nakashima-takeo/orbe/blob/main/"
    + "Sources/Orbe/Features/Harness/HarnessTabHostView+LinkHover.swift?plain=1&tab=readme#L140-L185"
  static let bottomURL =
    "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/"

  static let reply = """
    リンクホバーの実装結果をまとめました。

    - 通常リンク: [Anthropic API 概要](\(normalURL)) を確認できます。
    - インラインコード内包リンク: [`HarnessLinkHoverController` 仕様](\(codeLinkURL)) はコード部分と文字部分の下線が一体で強調されます。
    - 不許可リンク（危険文字混入）: [危険文字入り URL](https://evil.example/a\u{202E}b) はプレーンテキストのまま描画されます。

    長い URL の参照先として [実装ソースの該当行](\(longURL)) を開く前に実ホスト名と末尾を確認できます。

    ## 補足メモ

    ハーネス面のストリーム表示領域は浮遊コンポーザーカードより上に収まり、チップは非対話の層として重ねます。

    1. ドラッグによるテキスト選択とコピー純度へ干渉しないこと。
    2. 縦スクロールおよび表の横スクロール開始時に即座に消去されること。
    3. スクロールバーつまみや発言ジャンプバー上ではリンクホバーを発火させないこと。
    4. セッション切替・`/` 補完開閉・`⌘E` エディター切替・ウィンドウ非アクティブ化で張り付かないこと。

    下端帯の退避確認用リンク: [Swift 公式ドキュメント](\(bottomURL)) はストリーム下端 44pt 帯でホバーしたときに右下へ退避します。
    """

  @MainActor
  static func makeModel() -> HarnessStreamModel {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-7", state: .idle, isConnected: true)
    ]
    let prompt = "ハーネス面の Markdown リンクホバーの見た目と退避位置を確認したい"
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(kind: .human, summary: prompt, shown: prompt)
      ]),
      .message(text: reply),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-7", durationMs: 18_200))),
    ]
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      cwd: "/Users/demo/github/orbe",
      sessions: sessions,
      entriesBySession: ["s1": entries],
      pendingBySession: [:],
      previewNow: DesignSceneFixtures.designOpenedAt,
      previewTurnStartedAt: DesignSceneFixtures.harnessPreviewTurnStartedAt,
      usageStore: DesignSceneFixtures.harnessPreviewUsageStore(),
      workingLocation: DesignSceneFixtures.harnessWorkingLocation()
    )
  }
}

@MainActor
private final class HarnessLinkHoverFlowStage {
  let model: HarnessStreamModel
  let host: HarnessTabHostView
  let window: OrbeWindowFake
  private var lastHoveredURL: String?
  private var lastExpectedCorner: LinkHoverPlacement.Corner?

  init(size: NSSize) throws {
    let translucency = ChromeTranslucency()
    model = HarnessLinkHoverFixture.makeModel()
    host = HarnessTabHostView(translucency: translucency)
    host.frame = NSRect(origin: .zero, size: size)
    window = OrbeWindowFake(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isKey = true
    window.contentView = host
    let hostForEvents = host
    window.onDidSendPointerEvent = { [weak hostForEvents] event in
      hostForEvents?.handleDidSendPointerEvent(event)
    }

    let root = HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, translucency)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
      .environment(\.harnessLinkHoverController, host.linkHoverController)
      .frame(width: size.width, height: size.height)
    let hosting = NSHostingView(rootView: root)
    host.setContent(hosting)
    settle(0.3)

    let hostRef = host
    pumpMain(
      until: {
        hostRef.layoutSubtreeIfNeeded()
        hostRef.displayIfNeeded()
        return !hostRef.linkHoverController.resolvedStreamViewportRect(in: hostRef).isEmpty
          && self.findHitPoint(for: HarnessLinkHoverFixture.normalURL) != nil
      },
      timeout: 3, "ストリーム領域とリンクヒット矩形が揃う")
  }

  func tearDown() {
    host.teardownLinkHover(forClose: true)
    window.contentView = nil
    model.cancelBackgroundWork()
  }

  func clearHover() {
    lastHoveredURL = nil
    lastExpectedCorner = nil
    host.clearHoveredLink()
    settle(0.05)
  }

  func hover(url: String, expectCorner: LinkHoverPlacement.Corner = .bottomLeft) throws {
    lastHoveredURL = url
    lastExpectedCorner = expectCorner
    let point = try XCTUnwrap(findHitPoint(for: url), "リンク矩形が見つかる: \(url)")
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
        pressure: 0))
    window.pointer = point
    window.sendEvent(event)
    settle(0.08)
    XCTAssertEqual(host.linkHoverController.hoveredURL, url)
    XCTAssertEqual(host.linkHover?.model.corner, expectCorner)
  }

  /// 下端確認リンクがストリーム表示領域の下端 44pt 帯へ来るように実スクロール位置を合わせる。
  func scrollBottomLinkIntoBottomBand() throws {
    clearHover()
    guard let scrollView = findStreamScrollView() else {
      XCTFail("前提: ストリームの NSScrollView が存在する")
      return
    }
    let anchor = try XCTUnwrap(findAnchor(for: HarnessLinkHoverFixture.bottomURL))
    let hit = try XCTUnwrap(
      anchor.storage.rects.first { $0.url.absoluteString == HarnessLinkHoverFixture.bottomURL })
    let rectInDoc = anchor.convert(hit.rect, to: scrollView.documentView)
    let clipHeight = scrollView.contentView.bounds.height
    let targetOriginY: CGFloat
    if scrollView.documentView?.isFlipped == true {
      targetOriginY = max(0, rectInDoc.midY - (clipHeight - 18))
    } else {
      targetOriginY = max(0, rectInDoc.midY - 18)
    }
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetOriginY))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    settle(0.15)
  }

  func capturePair(name: String, index: Int, label: String, dir: URL) throws {
    for dark in [true, false] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance
      host.appearance = appearance
      settle(0.06)
      if let url = lastHoveredURL, let corner = lastExpectedCorner {
        try hover(url: url, expectCorner: corner)
      }
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(format: "%@_%02d_%@%@.png", name, index, label, dark ? "" : "_light"))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  private func findStreamScrollView() -> NSScrollView? {
    collectViews(of: NSScrollView.self, in: host).max { $0.frame.height < $1.frame.height }
  }

  private func findAnchor(for urlString: String) -> HarnessLinkHitAnchorView? {
    collectViews(of: HarnessLinkHitAnchorView.self, in: host).first { anchor in
      anchor.storage.rects.contains { $0.url.absoluteString == urlString }
    }
  }

  private func findHitPoint(for urlString: String) -> NSPoint? {
    guard let anchor = findAnchor(for: urlString),
      let rect = anchor.storage.rects.first(where: { $0.url.absoluteString == urlString })?.rect
    else { return nil }
    return anchor.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
  }

  private func collectViews<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
    var result: [T] = []
    if let match = root as? T { result.append(match) }
    for sub in root.subviews { result.append(contentsOf: collectViews(of: type, in: sub)) }
    return result
  }

  private func settle(_ seconds: TimeInterval) {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    host.layoutSubtreeIfNeeded()
  }
}
