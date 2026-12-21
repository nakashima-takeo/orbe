import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス Assistant 本文 Markdown リンクの通常ホバー（修飾キー不要）の視覚 flow（Dark / Light 両外観）。
/// 実 `HarnessTabHostView` + 実 `HarnessTabScreenView` + 実 `LinkHoverOverlay` + 実 `UpdateToastView` 上で、
/// 通常ホバー（本文ビューポート左下・コンポーザー上・下線強調）→ 複合リンク／隣接同一 URL 単体強調 →
/// 下端帯＋更新トースト共存時の左上退避 → 危険文字 `\u{202E}` 強調 → リンク外移動で即消去、を撮影する。
extension DesignFlowSnapshotTests {
  func testHarnessLinkHover() throws {
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessLinkHoverFlowStage(size: NSSize(width: 920, height: 620), dark: dark)
      defer { stage.tearDown() }

      try stage.hover(
        url: HarnessLinkHoverFlowStage.primaryURL, expectCorner: .bottomLeft, toast: false)
      try stage.capture(index: 0, label: "default_link_hover", dark: dark, dir: dir)

      try stage.hover(
        url: HarnessLinkHoverFlowStage.sameURL, occurrence: 0, expectCorner: .bottomLeft,
        toast: false)
      try stage.capture(index: 1, label: "adjacent_same_url_single_emphasis", dark: dark, dir: dir)

      try stage.hoverBottomRetreatWithToast(url: HarnessLinkHoverFlowStage.longURL)
      try stage.capture(index: 2, label: "bottom_retreat_with_toast", dark: dark, dir: dir)

      try stage.hover(
        url: HarnessLinkHoverFlowStage.userinfoSpoofURL, expectCorner: .bottomLeft, toast: false)
      try stage.capture(index: 3, label: "userinfo_spoof_hover", dark: dark, dir: dir)

      stage.clearHover()
      try stage.capture(index: 4, label: "cleared", dark: dark, dir: dir)
    }
  }
}

@MainActor
private final class HarnessLinkHoverFlowStage {
  static let primaryURL = "https://github.com/nakashima-takeo/orbe/issues/714"
  static let sameURL = "https://example.com/shared-doc"
  static let longURL =
    "https://github.com/nakashima-takeo/orbe/blob/main/"
    + "Sources/Orbe/Features/Harness/StreamUI/HarnessTextLayoutManager.swift?plain=1#L1-L120"
  static let userinfoSpoofURL =
    "https://github.com@evil.example/nakashima-takeo/orbe/pull/714"

  private let window: OrbeWindowFake
  private let container: NSView
  private let host: HarnessTabHostView
  private let body: HarnessTabBody
  private let toastHost: PassthroughHostingView<HarnessFlowToastLayer>
  private let stream: HarnessStreamModel
  private let updateState: UpdateState

  init(size: NSSize, dark: Bool) throws {
    let translucency = ChromeTranslucency()
    updateState = UpdateState(currentVersion: "0.27.0")
    host = HarnessTabHostView(translucency: translucency)
    host.updateStateOverride = updateState
    body = HarnessTabBody(
      conversationId: UUID(), cwd: "/Users/demo/github/orbe", hostView: host, binding: .dormant)
    stream = HarnessStreamModel(
      body: body, actions: .none, localization: LocalizationStore(language: .ja),
      usageStore: DesignSceneFixtures.harnessPreviewUsageStore())
    host.streamModel = stream
    Self.populatePreview(into: stream)

    let screenHost = NSHostingView(
      rootView: HarnessTabScreenView(model: stream)
        .environment(\.chromeTranslucency, translucency)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessLinkHover, host.linkHoverController)
    )
    host.setContent(screenHost)

    container = NSView(frame: NSRect(origin: .zero, size: size))
    host.frame = container.bounds
    host.autoresizingMask = [.width, .height]
    container.addSubview(host)

    toastHost = PassthroughHostingView(
      rootView: HarnessFlowToastLayer(updateState: updateState, translucency: translucency))
    toastHost.wantsLayer = true
    toastHost.layer?.isOpaque = false
    toastHost.frame = container.bounds
    toastHost.autoresizingMask = [.width, .height]
    container.addSubview(toastHost)

    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window = OrbeWindowFake(
      contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    container.appearance = appearance
    window.isKey = true
    window.contentView = container
    settle()
  }

  func tearDown() {
    host.teardownLinkHover()
    window.contentView = nil
    stream.cancelBackgroundWork()
  }

  func hover(
    url: String,
    occurrence: Int = 0,
    expectCorner: LinkHoverPlacement.Corner,
    toast: Bool
  ) throws {
    syncToast(visible: toast)
    let (textView, hit) = try findLinkHit(url: url, occurrence: occurrence)
    let winPoint = textView.convert(NSPoint(x: hit.rect.midX, y: hit.rect.midY), to: nil)
    window.pointer = winPoint
    textView.mouseMoved(with: try makeMoveEvent(at: winPoint))
    settle()
    XCTAssertEqual(host.linkHover?.model.corner, expectCorner)
    XCTAssertNotNil(host.linkHover?.model.display)
  }

  func hoverBottomRetreatWithToast(url: String) throws {
    syncToast(visible: true)
    let (textView, hit) = try findLinkHit(url: url, occurrence: 0)
    let viewport = host.linkHoverViewportRect
    let bottomLeftInHost = NSPoint(x: viewport.minX + 80, y: viewport.minY + 14)
    let winPoint = host.convert(bottomLeftInHost, to: nil)
    window.pointer = winPoint
    XCTAssertTrue(
      host.linkHoverController.updateHover(
        owner: textView, link: hit.payload, windowPoint: winPoint))
    settle()
    XCTAssertEqual(host.linkHover?.model.corner, .topLeft)
    XCTAssertNotNil(host.linkHover?.model.display)
  }

  func clearHover() {
    syncToast(visible: false)
    host.clearHoveredLink()
    settle()
    XCTAssertNil(host.linkHover?.model.display)
  }

  func capture(index: Int, label: String, dark: Bool, dir: URL) throws {
    let rep = try XCTUnwrap(container.bitmapImageRepForCachingDisplay(in: container.bounds))
    container.cacheDisplay(in: container.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(
        format: "harness_link_hover_%02d_%@%@.png", index, label, dark ? "" : "_light"))
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  private func syncToast(visible: Bool) {
    if visible, !updateState.toastVisible {
      updateState.markReady(
        UpdateState.ReadyInfo(
          version: "0.28.0", notes: DesignSceneFixtures.updateSampleNotes, date: nil,
          size: 13_000_000))
    } else if !visible, updateState.toastVisible {
      updateState.dismissToast()
    }
    settle()
  }

  private func findLinkHit(url: String, occurrence: Int) throws -> (
    HarnessInlineLinkTextView, HarnessTextLayoutManager.LinkHitRect
  ) {
    var matches: [(HarnessInlineLinkTextView, HarnessTextLayoutManager.LinkHitRect)] = []
    var queue: [NSView] = [host]
    while !queue.isEmpty {
      let node = queue.removeFirst()
      if let textView = node as? HarnessInlineLinkTextView, let container = textView.textContainer {
        for hit in textView.harnessLayoutManager.linkHitRects(
          in: container, origin: textView.textContainerOrigin)
        where hit.payload.url.absoluteString == url {
          matches.append((textView, hit))
        }
      }
      queue.append(contentsOf: node.subviews)
    }
    XCTAssertGreaterThan(matches.count, occurrence, "対象 URL が見つかる: \(url)")
    return matches[occurrence]
  }

  private func makeMoveEvent(at windowPoint: NSPoint) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: windowPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
        pressure: 0))
  }

  private func settle() {
    container.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    container.layoutSubtreeIfNeeded()
  }

  private static func populatePreview(into stream: HarnessStreamModel) {
    let markdown = """
      ## リンクホバー検証（通常ホバー・修飾キー不要）

      Issue 仕様は [Issue #714 と `HarnessTextLayoutManager`](https://github.com/nakashima-takeo/orbe/issues/714) を参照してください。

      同一 URL の隣接リンク（左のみ下線強調）: [仕様書（左）](https://example.com/shared-doc)[補足（右）](https://example.com/shared-doc)

      実装ファイル: [`HarnessTextLayoutManager.swift`](\(longURL))

      `userinfo@` 偽装 URL（実ホストのみ主色強調）: [見かけ上は GitHub](\(userinfoSpoofURL))
      """
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: .human, summary: "ハーネスのリンクホバーとインラインコード描画を確認したい",
          shown: "ハーネスのリンクホバーとインラインコード描画を確認したい")
      ]),
      .message(text: markdown),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-7", durationMs: 4_800))),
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
      previewNow: DesignSceneFixtures.designOpenedAt,
      workingLocation: DesignSceneFixtures.harnessWorkingLocation()
    )
    stream.reloadAll()
  }
}

private final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct HarnessFlowToastLayer: View {
  let updateState: UpdateState
  let translucency: ChromeTranslucency

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Color.clear
      if updateState.toastVisible {
        UpdateToastView(state: updateState)
          .padding(Theme.Space.bar)
      }
    }
    .allowsHitTesting(false)
    .environment(\.chromeTranslucency, translucency)
    .environment(\.localization, LocalizationStore(language: .ja))
  }
}
