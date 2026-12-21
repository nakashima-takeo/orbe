import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス Assistant 本文 Markdown リンクの通常ホバー（修飾キー不要）の視覚 flow（Dark / Light 両外観）。
/// 実 `WindowController` + 実 `HarnessTabHostView` + 実 `HarnessTabScreenView` + 実 `LinkHoverOverlay` +
/// 実 `UpdateToastView` 上で、通常ホバー（本文ビューポート左下・コンポーザー上・下線強調）→
/// 同一 URL 隣接リンク単体強調 → 下端帯＋更新トースト共存時の左上退避 → `userinfo@` 偽装 URL 強調 →
/// リンク外移動で即消去、を撮影する。
extension DesignFlowSnapshotTests {
  func testHarnessLinkHover() throws {
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessLinkHoverFlowStage(size: NSSize(width: 920, height: 640), dark: dark)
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
  private let controller: WindowController
  private let host: HarnessTabHostView
  private let stream: HarnessStreamModel

  init(size: NSSize, dark: Bool) throws {
    let dir = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [TabState(cwd: dir, agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(state).write(to: try XCTUnwrap(WorkspacePersistence.fileURL))

    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = appearance
    controller = WindowController(window: window)
    window.contentView?.appearance = appearance
    window.isKey = true

    let opened = try XCTUnwrap(
      controller.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let harnessTab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
    harnessTab.harnessBody?.cancelResumeTask()
    host = try XCTUnwrap(harnessTab.harnessBody?.hostView)
    stream = try XCTUnwrap(host.streamModel)
    Self.populatePreview(into: stream)
    settle()
  }

  func tearDown() {
    host.teardownLinkHover()
    controller.finalizeHarnessForTermination()
    window.contentView = nil
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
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
    let target = try XCTUnwrap(window.contentView)
    let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
    target.cacheDisplay(in: target.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(
        format: "harness_link_hover_%02d_%@%@.png", index, label, dark ? "" : "_light"))
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }

  private func syncToast(visible: Bool) {
    let updateState = controller.updateState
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
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    window.contentView?.layoutSubtreeIfNeeded()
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
