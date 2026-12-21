import AppKit
import GhosttyKit

/// 端末リンクの ⌘ ホバー URL プレビューおよび `MOUSE_SHAPE` ポインタ形状制御（遅延マウント・世代ガード・破棄）。
extension SurfaceView {
  /// 検索バー表示中に `.topLeft` 退避チップから控除する上端右側占有幅。
  static let linkHoverSearchBarReservedTrailing: CGFloat =
    SearchBar.barWidth + SearchBar.trailingInset + LinkHoverPlacement.inset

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
    let overlay = ensureLinkHoverOverlay()
    overlay.updateTopTrailingReserved(linkHoverTopTrailingReserved)
    overlay.update(url: url, windowPoint: windowPoint)
    if overlay.isHidden { overlay.isHidden = false }
  }

  /// libghostty の `MOUSE_SHAPE` 通知を反映する。
  /// 遅延到着で害が出る `POINTER` のみ世代照合とキー窓・可視・ポインタ所有を検証し、
  /// 非リンク形状（通常テキスト・TUI 形状等）は割り込みクリア後も取り込む。
  func applyMouseShape(_ shape: ghostty_action_mouse_shape_e, generation: UInt64?) {
    if shape == GHOSTTY_MOUSE_SHAPE_POINTER {
      if let generation, generation != hoverLinkGeneration { return }
      guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor,
        ownsPointer(at: window.mouseLocationOutsideOfEventStream)
      else { return }
    }
    mouseShape = shape
    if shape != GHOSTTY_MOUSE_SHAPE_POINTER {
      nonLinkMouseShape = shape
    }
    syncPointerCursorIfOwned()
  }

  /// 現在のホバープレビューを即座に消し、世代を進めて保留中の古い非同期通知を無効化する。
  /// リンクホバー用の指カーソル中であれば直前の非リンク形状へ戻し、可視・所有時（窓離脱を除く）は即時適用する。
  /// 非表示化・窓離脱・非所有時は、窓内に指カーソルが残留している場合のみ矢印へ戻してカーソル矩形を再評価させる。
  func clearHoveredLink(detaching: Bool = false) {
    hoverLinkGeneration &+= 1
    hideHoveredLink()
    guard mouseShape == GHOSTTY_MOUSE_SHAPE_POINTER else { return }
    mouseShape = nonLinkMouseShape
    guard let window, window.isKeyWindow else { return }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    if !detaching, !isHiddenOrHasHiddenAncestor, ownsPointer(at: windowPoint) {
      resolvedCursor.set()
    } else if NSCursor.current === NSCursor.pointingHand, let contentView = window.contentView {
      let pointInContent = contentView.convert(windowPoint, from: nil)
      if contentView.bounds.contains(pointInContent) {
        NSCursor.arrow.set()
        window.invalidateCursorRects(for: contentView)
      }
    }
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
    linkHover.updatePointer(windowPoint: windowPoint)
  }

  /// `SearchBar` 表示有無に応じて `.topLeft` 退避時の右側控除幅を同期する。
  func updateLinkHoverTopTrailingReserved() {
    linkHover?.updateTopTrailingReserved(linkHoverTopTrailingReserved)
  }

  private var linkHoverTopTrailingReserved: CGFloat {
    searchBar != nil ? Self.linkHoverSearchBarReservedTrailing : 0
  }

  private func hideHoveredLink() {
    linkHover?.clear()
    if let overlay = linkHover, !overlay.isHidden { overlay.isHidden = true }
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
