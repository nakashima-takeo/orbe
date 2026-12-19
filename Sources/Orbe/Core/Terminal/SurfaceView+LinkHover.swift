import AppKit

/// 端末リンクの ⌘ ホバー URL プレビュー制御（遅延マウント・世代ガード・破棄）。
extension SurfaceView {
  /// 所属ウィンドウのアップデート状態（`UpdateToastView` の表示有無参照用）。
  var updateState: UpdateState? {
    (window?.delegate as? WindowController)?.updateState
  }

  /// libghostty の `MOUSE_OVER_LINK` 通知を反映する。
  /// クリア後に遅延到着した古い通知は世代不一致で破棄し、非空 URL はキー窓・可視・ポインタ所有を満たす間だけ表示する。
  func applyHoveredLink(_ url: String?, generation: UInt64?) {
    if let generation, generation != hoverLinkGeneration { return }
    guard let url, !url.isEmpty else {
      hideHoveredLink()
      return
    }
    guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else {
      hideHoveredLink()
      return
    }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    guard ownsPointer(at: windowPoint) else {
      hideHoveredLink()
      return
    }
    let localPoint = convert(windowPoint, from: nil)
    let overlay = ensureLinkHoverOverlay()
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved)
    overlay.update(url: url, pointer: localPoint, viewportSize: bounds.size)
    overlay.isHidden = false
  }

  /// 現在のホバープレビューを即座に消し、世代を進めて保留中の古い非同期通知を無効化する。
  func clearHoveredLink() {
    hoverLinkGeneration &+= 1
    hideHoveredLink()
  }

  /// ウィンドウからデタッチされたときにオーバーレイを破棄する（再アタッチ時は最新の環境で遅延再生成する）。
  func teardownLinkHover() {
    clearHoveredLink()
    linkHover?.removeFromSuperview()
    linkHover = nil
  }

  /// 表示中のホバープレビューへポインタ位置を届け、左下帯重複時の退避を更新する。
  func updateHoverPointer(at windowPoint: NSPoint) {
    guard let linkHover, !linkHover.isHidden else { return }
    linkHover.updatePointer(convert(windowPoint, from: nil), viewportSize: bounds.size)
  }

  /// 表示中のホバープレビューへビューポート寸法変化を反映する。
  func updateLinkHoverViewportSize() {
    guard let linkHover, !linkHover.isHidden else { return }
    linkHover.updateViewportSize(bounds.size)
  }

  /// `SearchBar` 表示有無に応じて `.topLeft` 退避時の右側控除幅を同期する。
  func updateLinkHoverTopTrailingReserved() {
    linkHover?.updateTopTrailingReserved(linkHoverTopTrailingReserved)
  }

  private var linkHoverTopTrailingReserved: CGFloat {
    searchBar != nil ? LinkHoverPlacement.searchBarReservedTrailing : 0
  }

  private func hideHoveredLink() {
    linkHover?.clear()
    linkHover?.isHidden = true
  }

  private func ensureLinkHoverOverlay() -> LinkHoverOverlay {
    if let existing = linkHover { return existing }
    let overlay = LinkHoverOverlay(
      translucency: chromeTranslucency ?? ChromeTranslucency(),
      updateState: updateState)
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved)
    overlay.frame = bounds
    overlay.autoresizingMask = [.width, .height]
    if let first = subviews.first {
      addSubview(overlay, positioned: .below, relativeTo: first)
    } else {
      addSubview(overlay)
    }
    linkHover = overlay
    return overlay
  }
}
