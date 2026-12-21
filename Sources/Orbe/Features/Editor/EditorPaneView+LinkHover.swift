import AppKit

/// エディター面のリンクホバー URL プレビュー制御（`dockHost` 直下への遅延マウント・表示可否ゲート・
/// 非モーダル `dockHost` 札の上端右側控除・破棄）。
extension EditorPaneView {
  /// 所属ウィンドウのアップデート状態（`UpdateToastView` の表示有無参照用）。
  var updateState: UpdateState? {
    (window?.delegate as? WindowController)?.updateState
  }

  /// ウィンドウ前面のホストオーバーレイ（パレット・ヘルプ・タブ追加メニュー等）が表示中か。
  var isHostOverlayPresented: Bool {
    ((window?.delegate as? WindowController)?.model.overlay ?? .none) != .none
  }

  /// ホバーチップの配置基準となる本文ビューポート矩形（`belowBar` の flipped 座標系）。
  var linkHoverViewportRect: NSRect {
    diffList != nil ? diffStackRect : bodyRect
  }

  /// エディター面がリンクホバープレビューを表示してよいかの単一ゲート。
  var canShowLinkHover: Bool {
    isFaceVisible && !isPeeking && !popup.isOpen && !itemList.isOpen && !confirm.isShown
      && !isHostOverlayPresented
  }

  func applyHoveredLink(_ url: String?, at windowPoint: NSPoint?) {
    guard let url, !url.isEmpty, let windowPoint, canShowLinkHover else {
      clearHoveredLink()
      return
    }
    let viewport = linkHoverViewportRect
    guard !viewport.isEmpty else {
      clearHoveredLink()
      return
    }
    let overlay = ensureLinkHoverOverlay()
    if overlay.frame != viewport { overlay.frame = viewport }
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved())
    overlay.update(url: url, windowPoint: windowPoint)
    if overlay.isHidden { overlay.isHidden = false }
  }

  func clearHoveredLink() {
    linkHover?.clear()
    if let overlay = linkHover, !overlay.isHidden { overlay.isHidden = true }
  }

  func teardownLinkHover() {
    clearHoveredLink()
    linkHover?.removeFromSuperview()
    linkHover = nil
  }

  func layoutLinkHover() {
    guard let linkHover else { return }
    let viewport = linkHoverViewportRect
    if linkHover.frame != viewport { linkHover.frame = viewport }
    linkHover.updateTopTrailingReserved(linkHoverTopTrailingReserved())
  }

  func updateLinkHoverTopTrailingReserved() {
    linkHover?.updateTopTrailingReserved(linkHoverTopTrailingReserved())
  }

  /// `!popup.isOpen` 中に本体上端帯へ掛かる非モーダル `dockHost` 札の右側占有幅を算出する。
  func linkHoverTopTrailingReserved() -> CGFloat {
    guard !popup.isOpen, !dockHost.itemFrames.isEmpty else { return 0 }
    let viewport = linkHoverViewportRect
    guard !viewport.isEmpty else { return 0 }
    let topBand = CGRect(
      x: viewport.minX,
      y: viewport.minY,
      width: viewport.width,
      height: LinkHoverPlacement.inset + 32)
    var reserved: CGFloat = 0
    for itemFrame in dockHost.itemFrames where !itemFrame.isEmpty {
      let inBelowBar = belowBar.convert(itemFrame, from: dockHost)
      guard inBelowBar.intersects(topBand) else { continue }
      reserved = max(reserved, max(0, viewport.maxX - inBelowBar.minX) + LinkHoverPlacement.inset)
    }
    return reserved
  }

  /// `belowBar` の `dockHost` 直下（`sidebarHandle` より上、`dockHost`・`itemListHost`・`barHost`・
  /// `confirmHost` より下）へ遅延配置し、本体差し替え（`installBody`）でも Z 順を維持する。
  private func ensureLinkHoverOverlay() -> LinkHoverOverlay {
    if let existing = linkHover { return existing }
    let overlay = LinkHoverOverlay(
      translucency: translucency ?? ChromeTranslucency(),
      updateState: updateState)
    overlay.autoresizingMask = []
    overlay.frame = linkHoverViewportRect
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved())
    belowBar.addSubview(overlay, positioned: .below, relativeTo: dockHost)
    linkHover = overlay
    return overlay
  }
}
