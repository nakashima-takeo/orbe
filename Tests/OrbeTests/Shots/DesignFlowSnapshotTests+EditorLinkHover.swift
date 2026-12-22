import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// エディター面のリンクホバー URL プレビュー flow（Dark / Light 両外観）。
/// コード本文 ⌘ ホバー（通常 URL・危険文字 `\u{202E}` 入り日本語元記述・下端帯右下退避）と、
/// PR 概要／PR コメント Markdown リンク通常ホバー・非モーダル失敗札共存時の左上退避控除を実画面で撮影する。
extension DesignFlowSnapshotTests {
  func testEditorLinkHover() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let dir = previewDir("flows")
    try captureCodeHoverSteps(dir: dir)
    try capturePullRequestHoverSteps(dir: dir)
  }

  private func captureCodeHoverSteps(dir: URL) throws {
    let stage = try EditorCodeLinkHoverStage(size: NSSize(width: 1100, height: 680))
    defer { stage.tearDown() }

    let shots = [
      EditorLinkHoverShot(
        index: 0, label: "code_cmd_hover", url: EditorCodeLinkHoverStage.normalURL,
        corner: .bottomLeft),
      EditorLinkHoverShot(
        index: 1, label: "code_unsafe_bidi_hover", url: EditorCodeLinkHoverStage.spoofURL,
        corner: .bottomLeft),
      EditorLinkHoverShot(
        index: 2, label: "code_bottom_retreat", url: EditorCodeLinkHoverStage.bottomURL,
        corner: .bottomRight),
    ]
    for shot in shots { try stage.capturePair(shot, dir: dir) }
  }

  private func capturePullRequestHoverSteps(dir: URL) throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let stage = try EditorPrLinkHoverStage(
      size: NSSize(width: 1100, height: 680), queriesRoot: queriesRoot)
    defer { stage.tearDown() }

    try stage.openOverviewDescription()
    try stage.captureOverviewHoverPair(
      EditorLinkHoverShot(
        index: 3, label: "pr_overview_link_hover",
        url: "https://github.com/orbe/orbe/issues/120", corner: .bottomLeft), dir: dir)
    try stage.openCommentDiff()
    try stage.captureCommentHoverPair(
      EditorLinkHoverShot(
        index: 4, label: "pr_comment_link_hover",
        url: "https://example.com/hooks", corner: .bottomLeft), dir: dir)
    try stage.prepareDockCardTopLeftReserve()
    try stage.captureOverviewHoverPair(
      EditorLinkHoverShot(
        index: 5, label: "dock_card_top_left_reserve",
        url: "https://github.com/orbe/orbe/issues/120", corner: .topLeft), dir: dir)
  }
}

private struct EditorLinkHoverShot {
  let index: Int
  let label: String
  let url: String
  let corner: LinkHoverPlacement.Corner
}

@MainActor
private func makeHoverEvent(
  at windowPoint: NSPoint, flags: NSEvent.ModifierFlags, in window: NSWindow
) throws -> NSEvent {
  try XCTUnwrap(
    NSEvent.mouseEvent(
      with: .mouseMoved, location: windowPoint, modifierFlags: flags, timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
}

@MainActor
private func writePanePNG(
  _ pane: EditorPaneView, shot: EditorLinkHoverShot, dark: Bool, dir: URL
) throws {
  let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
  pane.cacheDisplay(in: pane.bounds, to: rep)
  let file = dir.appendingPathComponent(
    String(format: "editor_link_hover_%02d_%@%@.png", shot.index, shot.label, dark ? "" : "_light"))
  try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
  print("[flow] wrote \(file.path)")
}

@MainActor
private final class EditorCodeLinkHoverStage {
  static let normalURL = "https://github.com/nakashima-takeo/orbe/pull/685"
  static let spoofURL = "https://evil.example/日本語/\u{202E}lmth.kcom"
  static let bottomURL =
    "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/"

  private let window: OrbeWindowFake
  private let group: TabGroup
  private let faces: GroupFacesView
  private let pane: EditorPaneView
  private let document: EditorDocument
  private let surface: MetalTextSurface
  private let dirURL: URL

  init(size: NSSize) throws {
    dirURL = TestScratch.caseDir.appendingPathComponent(
      "editor-link-hover-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
    let fileURL = dirURL.appendingPathComponent("LinkPreviewSample.swift")
    try Self.sampleSource.write(to: fileURL, atomically: true, encoding: .utf8)
    let queriesRoot = Bundle(for: DesignFlowSnapshotTests.self).bundleURL
      .deletingLastPathComponent()
    group = TabGroup(
      key: dirURL.path,
      editorSurfaces: EditorSurfaces(queriesRoot: queriesRoot, language: { .ja }))
    faces = group.view
    pane = faces.editor
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isKey = true
    faces.frame = NSRect(origin: .zero, size: size)
    window.contentView = faces
    faces.show(.editor, animated: false)
    document = try group.editor.open(fileURL, as: .pinned)
    pane.sessionDidChange()
    pane.layoutSubtreeIfNeeded()
    surface = try XCTUnwrap(document.surface as? MetalTextSurface)
    window.makeFirstResponder(surface.placeView)
    _ = document.waitUntilCaughtUp()
    settle(0.2)
  }

  func tearDown() {
    pane.teardownLinkHover()
    window.contentView = nil
    try? FileManager.default.removeItem(at: dirURL)
  }

  func capturePair(_ shot: EditorLinkHoverShot, dir: URL) throws {
    for dark in [true, false] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance
      faces.appearance = appearance
      settle(0.06)
      try hoverCommand(url: shot.url, expectCorner: shot.corner)
      try writePanePNG(pane, shot: shot, dark: dark, dir: dir)
    }
  }

  private func hoverCommand(url rawURL: String, expectCorner: LinkHoverPlacement.Corner) throws {
    window.makeFirstResponder(surface.placeView)
    surface.flush()
    let local = try XCTUnwrap(findURLPoint(rawURL: rawURL), "本文中に URL が見つかる: \(rawURL)")
    let origin = surface.place?.origin(of: surface) ?? .zero
    let viewPoint = CGPoint(x: local.x + origin.x, y: local.y + origin.y)
    let windowPoint = surface.placeView.convert(viewPoint, to: nil)
    surface.placeView.mouseMoved(
      with: try makeHoverEvent(at: windowPoint, flags: [.command], in: window))
    surface.flush()
    settle(0.05)
    XCTAssertEqual(pane.linkHover?.model.corner, expectCorner)
    XCTAssertNotNil(pane.linkHover?.model.display)
  }

  private func findURLPoint(rawURL: String) -> CGPoint? {
    for (lineIdx, line) in Self.sampleSource.components(separatedBy: "\n").enumerated()
    where line.contains(rawURL) {
      let y =
        surface.config.topInset
        + CGFloat(surface.rows.y(ofLine: lineIdx) - surface.scrollPosition.y)
        + surface.config.lineHeight / 2
      for x in stride(
        from: surface.surfaceLayout.text.minX + 4, to: surface.surfaceLayout.text.maxX, by: 6)
      where surface.linkMatch(at: CGPoint(x: x, y: y))?.raw == rawURL {
        return CGPoint(x: x, y: y)
      }
    }
    return nil
  }

  private func settle(_ seconds: TimeInterval) {
    pane.layoutSubtreeIfNeeded()
    surface.flush()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    pane.layoutSubtreeIfNeeded()
    surface.flush()
  }

  private static let sampleSource: String = {
    let longSpec =
      "https://github.com/nakashima-takeo/orbe/blob/main/"
      + "Sources/Orbe/Features/Editor/EditorPaneView+LinkHover.swift?plain=1#L1-L99"
    let filler = (7...32).map { "  let step\($0) = \"review item #\($0)\"" }.joined(separator: "\n")
    return """
      import Foundation

      enum LinkPreviewSample {
        let docs = "\(normalURL)"
        let spoof = "\(spoofURL)"
        let longSpec = "\(longSpec)"
      \(filler)
        let bottomLink = "\(bottomURL)"
      }
      """
  }()
}

@MainActor
private final class EditorPrLinkHoverStage {
  private let scene: PrFixtures.Scene
  private let window: OrbeWindowFake
  private var pane: EditorPaneView { scene.pane }

  init(size: NSSize, queriesRoot: URL) throws {
    scene = try PrFixtures.scene(.pullRequest, queriesRoot: queriesRoot, in: TestScratch.caseDir)
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isKey = true
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    scene.group.view.frame = NSRect(origin: .zero, size: size)
    window.contentView = scene.group.view
    scene.group.view.show(.editor, animated: false)
    pane.layoutSubtreeIfNeeded()
    let sceneRef = scene
    pumpMain(until: { sceneRef.isReady }, "PR の中身が揃う")
    let paneRef = pane
    pumpMain(until: { paneRef.diffList != nil }, "概要の一覧が出る")
    settle()
  }

  func tearDown() {
    pane.teardownLinkHover()
    window.contentView = nil
    scene.cleanup()
  }

  func openOverviewDescription() throws {
    scene.panel.isDescriptionOpen = true
    let paneRef = pane
    pumpMain(
      until: { (paneRef.diffList?.lead as? PrOverviewZone)?.isDescriptionSettled == true },
      "PR 概要の説明を組み終える")
    settle()
  }

  func openCommentDiff() throws {
    scene.openDiff()
    let sceneRef = scene
    pumpMain(until: { sceneRef.isDiffReady }, "StateHooks.swift の diff が揃う")
    settle()
    if let diff = pane.diff, let surface = diff.newSurface as? MetalTextSurface {
      surface.scroll(toFirstLine: 0)
      surface.flush()
    }
    settle()
  }

  /// 概要の一覧へ戻し、本物の非モーダル失敗札を右上へ出した上で狭幅かつ説明リンクを下端 44pt 帯へ配置する。
  func prepareDockCardTopLeftReserve() throws {
    if let key = pane.diff?.id {
      pane.headerDidPress(key, .back)
      let paneRef = pane
      pumpMain(until: { paneRef.diff == nil && paneRef.diffList != nil }, "概要の一覧へ戻る")
    }
    scene.panel.isDescriptionOpen = true
    pane.sidebar.setOpen(true)
    scene.faults.viewed = .reason("502")
    scene.panel.toggleViewed(PrFixtureReview.path)
    let state = try XCTUnwrap(scene.panel.state)
    pumpMain(until: { state.viewedFailure != nil }, "非モーダル失敗札が出る")

    let compactSize = NSSize(width: 660, height: 280)
    window.setContentSize(compactSize)
    scene.group.view.frame = NSRect(origin: .zero, size: compactSize)
    pane.layoutSubtreeIfNeeded()
    let paneRef = pane
    pumpMain(
      until: {
        (paneRef.diffList?.lead as? PrOverviewZone)?.isDescriptionSettled == true
          && !paneRef.dockHost.itemFrames.isEmpty
      }, "狭幅での説明組版と失敗札の矩形通知が揃う")
    settle()

    let stack = try currentStack()
    let lead = try XCTUnwrap(pane.diffList?.lead)
    let entry = try XCTUnwrap(stack.drawnEntry(of: ObjectIdentifier(lead)))
    let buttonFrame = try XCTUnwrap(
      findLinkButtonFrame(in: entry.hits, url: "https://github.com/orbe/orbe/issues/120"))
    let band = stack.sections[0].band
    let targetY = max(0, Double(CGFloat(band) + buttonFrame.midY) - Double(stack.size.height - 18))
    stack.placePosition(SIMD2(0, targetY))
    stack.place.flush()
    settle()
  }

  func captureOverviewHoverPair(_ shot: EditorLinkHoverShot, dir: URL) throws {
    try capturePair(shot, dir: dir) {
      let stack = try self.currentStack()
      let lead = try XCTUnwrap(self.pane.diffList?.lead)
      let entry = try XCTUnwrap(stack.drawnEntry(of: ObjectIdentifier(lead)))
      let rect = try XCTUnwrap(self.findLinkButtonFrame(in: entry.hits, url: shot.url))
      let placed = stack.geometry.placement(
        of: 0, header: stack.sections[0].band, position: stack.currentShown().position.y)
      let pt = CGPoint(x: rect.midX, y: CGFloat(placed.top + stack.sections[0].band) + rect.midY)
      try self.sendNormalHover(at: pt, in: stack.place.view, expectCorner: shot.corner)
    }
  }

  func captureCommentHoverPair(_ shot: EditorLinkHoverShot, dir: URL) throws {
    try capturePair(shot, dir: dir) {
      let diff = try XCTUnwrap(self.pane.diff)
      let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
      let commentZone = try XCTUnwrap(diff.comments?.zone(thread: "T_legacy"))
      let zoneID = ObjectIdentifier(commentZone)
      let entry = try XCTUnwrap(surface.zones[zoneID])
      let buttonFrame = try XCTUnwrap(self.findLinkButtonFrame(in: entry.hits, url: shot.url))
      let block = try XCTUnwrap(surface.rows.block(ofZone: zoneID))
      let zoneTop = surface.rows.top(ofBlock: block)
      let local = CGPoint(
        x: surface.surfaceLayout.text.minX + buttonFrame.midX,
        y: surface.topInset + CGFloat(zoneTop - surface.scrollPosition.y) + buttonFrame.midY)
      let origin = surface.place?.origin(of: surface) ?? .zero
      let viewPoint = CGPoint(x: local.x + origin.x, y: local.y + origin.y)
      let placeView = try XCTUnwrap(surface.place?.view)
      try self.sendNormalHover(at: viewPoint, in: placeView, expectCorner: shot.corner)
    }
  }

  private func sendNormalHover(
    at viewPoint: CGPoint, in view: MetalTextView, expectCorner: LinkHoverPlacement.Corner
  ) throws {
    let windowPoint = view.convert(viewPoint, to: nil)
    view.mouseMoved(with: try makeHoverEvent(at: windowPoint, flags: [], in: window))
    view.place?.flush()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    XCTAssertEqual(pane.linkHover?.model.corner, expectCorner)
    XCTAssertNotNil(pane.linkHover?.model.display)
  }

  private func capturePair(_ shot: EditorLinkHoverShot, dir: URL, hover: () throws -> Void) throws {
    for dark in [true, false] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance
      scene.group.view.appearance = appearance
      settle()
      try hover()
      pane.layoutSubtreeIfNeeded()
      try currentStack().place.flush()
      try writePanePNG(pane, shot: shot, dark: dark, dir: dir)
    }
  }

  private func findLinkButtonFrame(in hits: ZoneHits, url: String) -> CGRect? {
    hits.layers.compactMap { placed in
      placed.hits.buttons.first { $0.linkPreview == url }
        .map { $0.frame.offsetBy(dx: placed.origin.x, dy: placed.origin.y) }
    }.first
  }

  private func currentStack() throws -> MetalSurfaceStack {
    if let diff = pane.diff, let surface = diff.newSurface as? MetalTextSurface,
      let stack = surface.place?.stack
    {
      return stack
    }
    return try XCTUnwrap(pane.diffList?.stack as? MetalSurfaceStack)
  }

  private func settle() {
    pane.layoutSubtreeIfNeeded()
    if let list = pane.diffList {
      let sceneRef = scene
      pumpMain(until: { !list.preparingScheduled && sceneRef.isDiffReady }, "一覧の差分とコメントが揃う")
      for diff in list.prepared.values { waitDiff(diff) }
      (list.stack as? MetalSurfaceStack)?.place.flush()
    } else if let diff = pane.diff {
      waitDiff(diff)
      for surface in diff.shownSurfaces { (surface as? MetalTextSurface)?.flush() }
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
  }

  private func waitDiff(_ diff: EditorDiff) {
    _ = diff.old?.waitUntilCaughtUp()
    _ = diff.newRevision?.waitUntilCaughtUp()
    _ = diff.document?.waitUntilCaughtUp()
  }
}
