import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// エディター面の左下 URL プレビュー配置（`belowBar` の `dockHost` 直下 Z 順・本体差し替え耐性・
/// 単一表示可否ゲート・非モーダル `dockHost` 札の上端右側控除・`PrCommentBody` の `linkPreview` 付与・
/// `GroupFacesView` 切替／透かし／非アクティブ化／デタッチでの張り付き防止）を守る。
@MainActor
final class EditorLinkHoverTests: OrbeTestCase {
  /// `PrCommentBody.make` は Markdown リンク用の `ZoneButton` へ `url.absoluteString` を
  /// `linkPreview` として付与する（PR コメントと PR 概要の双方がこの組版を共有する）。
  func testPrCommentBodyAttachesLinkPreviewToMarkdownLinkButtons() {
    let body = PrCommentBody.make(
      "詳細は [仕様](https://github.com/nakashima-takeo/orbe/pull/685) を確認してください。",
      comment: "c1", suggestion: nil, width: 420)
    let buttons = body.layer.elements.compactMap { element -> ZoneButton? in
      if case .button(let button) = element { return button }
      return nil
    }
    XCTAssertFalse(buttons.isEmpty, "前提: Markdown リンクから ZoneButton が生成される")
    XCTAssertEqual(
      buttons.map(\.linkPreview),
      Array(repeating: "https://github.com/nakashima-takeo/orbe/pull/685", count: buttons.count))
  }

  /// `LinkHoverOverlay` は `belowBar` の `sidebarHandle` より上・`dockHost` より下に遅延配置され、
  /// 本体差し替え後も常に本文ビューより前面・`dockHost` より背面を維持し、非モーダル `dockHost` 札の上端右側控除が働く。
  func testEditorPaneLinkHoverMaintainsZOrderAcrossBodySwitchAndReservesDockWidth() throws {
    let fx = try makeEditorPaneFixture()
    let (window, group, faces, pane) = (fx.window, fx.group, fx.faces, fx.pane)
    let url = "https://github.com/nakashima-takeo/orbe/pull/685"
    let longURL =
      "https://github.com/nakashima-takeo/orbe/blob/main/Sources/Orbe/Features/Editor/EditorPaneView.swift"
    let midPoint = NSPoint(x: 560, y: 240)
    pane.hoveredLinkDidChange(url, at: midPoint)

    let overlay = try XCTUnwrap(pane.linkHover)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(visibleHoverText(pane), url)
    XCTAssertEqual(overlay.frame, pane.bodyRect, "本文ペイン（サイドバーの右・上バーの下）へ配置される")

    let bodyView = try XCTUnwrap(pane.belowBar.subviews.first { $0 === group.editor.body.view })
    try assertOverlayZOrder(overlay, in: pane, above: bodyView)

    // 別ファイルへ差し替えた後も Z 順は壊れず、切替直後は一度クリアされる。
    _ = try group.editor.open(fx.fileB, as: .pinned)
    pane.sessionDidChange()
    flush(window)
    XCTAssertNil(visibleHoverText(pane), "本体切替（show）で即クリアされる")
    pane.hoveredLinkDidChange(url, at: midPoint)
    let bodyViewB = try XCTUnwrap(pane.belowBar.subviews.first { $0 === group.editor.body.view })
    try assertOverlayZOrder(overlay, in: pane, above: bodyViewB)

    // 非モーダル dockHost 札が上端帯にある場合、.topLeft 退避時に右側占有幅を控除する。
    pane.sidebar.setOpen(false)
    flush(window)
    let dockFrameInDock = NSRect(x: 20, y: 10, width: 240, height: 48)
    pane.dockHost.itemFrames = [dockFrameInDock]
    pane.updateLinkHoverTopTrailingReserved()
    window.setContentSize(NSSize(width: 480, height: 540))
    faces.frame = NSRect(x: 0, y: 0, width: 480, height: 540)
    flush(window)
    pane.hoveredLinkDidChange(longURL, at: NSPoint(x: 240, y: 20))
    XCTAssertEqual(overlay.model.corner, .topLeft)
    let reserved = pane.linkHoverTopTrailingReserved()
    XCTAssertGreaterThan(reserved, 0)
    let expectedWithDock = max(0, pane.bodyRect.width - LinkHoverPlacement.inset - reserved)
    XCTAssertEqual(overlay.model.maxWidth, expectedWithDock, accuracy: 0.5)
  }

  /// 単一の表示可否ゲートは透かし・ポップアップ・窓非アクティブ化・全面全消去・デタッチで
  /// ホバーを即消去し、抑止状態中の再出現も構造的に拒否する。
  func testEditorPaneDisplayGateClearsAndBlocksReappearanceAcrossTransitions() throws {
    let fx = try makeEditorPaneFixture()
    let (window, faces, pane) = (fx.window, fx.faces, fx.pane)
    let url = "https://example.com/gate-check"
    let midPoint = NSPoint(x: 560, y: 240)

    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNotNil(visibleHoverText(pane))
    faces.show(.peek, animated: false)
    XCTAssertNil(visibleHoverText(pane), "⌥ 透かしで即消去される")
    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNil(visibleHoverText(pane), "⌥ 透かし中は表示ゲートで再出現を拒否する")
    faces.show(.editor, animated: false)

    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNotNil(visibleHoverText(pane))
    pane.popup.open(pane.commitPopup)
    XCTAssertNil(visibleHoverText(pane), "ポップアップ開で即消去される")
    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNil(visibleHoverText(pane), "ポップアップ表示中は外側本文からの再出現を拒否する")
    pane.popup.close(.escape)

    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNotNil(visibleHoverText(pane))
    window.isKey = false
    XCTAssertNil(visibleHoverText(pane), "windowDidResignKey で即消去される")
    window.isKey = true

    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNotNil(visibleHoverText(pane))
    faces.clearAllHoveredLinks()
    XCTAssertNil(visibleHoverText(pane), "GroupFacesView.clearAllHoveredLinks で即消去される")

    pane.hoveredLinkDidChange(url, at: midPoint)
    XCTAssertNotNil(pane.linkHover)
    faces.removeFromSuperview()
    XCTAssertNil(pane.linkHover, "デタッチ時にオーバーレイを破棄する")
  }

  private struct EditorPaneFixture {
    let window: OrbeWindowFake
    let group: TabGroup
    let faces: GroupFacesView
    let pane: EditorPaneView
    let fileB: URL
  }

  private func makeEditorPaneFixture() throws -> EditorPaneFixture {
    let dir = TestScratch.caseDir.path
    let fileA = TestScratch.caseDir.appendingPathComponent("a.swift")
    let fileB = TestScratch.caseDir.appendingPathComponent("b.swift")
    try "let a = \"https://example.com/a\"\n".write(to: fileA, atomically: true, encoding: .utf8)
    try "let b = \"https://example.com/b\"\n".write(to: fileB, atomically: true, encoding: .utf8)

    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 900, height: 540))
    window.isKey = true
    holdUntilTestEnds(window)

    let group = TabGroup(key: dir)
    let faces = group.view
    let pane = faces.editor
    faces.frame = NSRect(x: 0, y: 0, width: 900, height: 540)
    window.contentView = faces
    faces.show(.editor, animated: false)
    _ = try group.editor.open(fileA, as: .pinned)
    pane.sessionDidChange()
    flush(window)
    return EditorPaneFixture(window: window, group: group, faces: faces, pane: pane, fileB: fileB)
  }

  private func assertOverlayZOrder(
    _ overlay: LinkHoverOverlay, in pane: EditorPaneView, above bodyView: NSView
  ) throws {
    let subs = pane.belowBar.subviews
    let bodyIdx = try XCTUnwrap(subs.firstIndex(of: bodyView))
    let handleIdx = try XCTUnwrap(subs.firstIndex(of: pane.sidebarHandle))
    let overlayIdx = try XCTUnwrap(subs.firstIndex(of: overlay))
    let dockIdx = try XCTUnwrap(subs.firstIndex(of: pane.dockHost))
    XCTAssertGreaterThan(overlayIdx, bodyIdx, "ホバーオーバーレイは本体ビューより手前")
    XCTAssertGreaterThan(overlayIdx, handleIdx, "ホバーオーバーレイは sidebarHandle より手前")
    XCTAssertLessThan(overlayIdx, dockIdx, "ホバーオーバーレイは dockHost より背面")
  }

  private func visibleHoverText(_ pane: EditorPaneView) -> String? {
    guard let overlay = pane.linkHover, !overlay.isHidden, let display = overlay.model.display
    else { return nil }
    return display.runs.map(\.text).joined()
  }
}

@MainActor
private extension EditorBody {
  var view: NSView? {
    switch self {
    case .document(let shown): shown.view
    case .diff(let list): list.stack.view
    case .pullRequestNotice, .empty: nil
    }
  }
}
