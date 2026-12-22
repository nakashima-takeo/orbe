import AppKit
import SwiftUI

private struct HarnessLinkHoverKey: EnvironmentKey {
  static let defaultValue: HarnessLinkHoverController? = nil
}

extension EnvironmentValues {
  var harnessLinkHover: HarnessLinkHoverController? {
    get { self[HarnessLinkHoverKey.self] }
    set { self[HarnessLinkHoverKey.self] = newValue }
  }
}

/// ハーネスタブ単位の単一リンクホバー調停者。
/// 単一のアクティブリンク状態・ホバー中限定の祖先スクロール＆ストリーム領域アンカー監視・
/// オーバーレイ連動・カーソル安全復帰・URL 起動を担う。
@MainActor
final class HarnessLinkHoverController {
  private(set) weak var activeOwner: HarnessInlineLinkTextView?
  private(set) var activeLink: HarnessInlineLinkPayload?
  private(set) var isSlashPopupVisible = false

  var canShowLinkHover: () -> Bool = { true }
  var hostWindow: () -> NSWindow? = { nil }
  var streamAnchorView: () -> NSView? = { nil }
  var onApplyOverlay: ((_ url: String, _ windowPoint: NSPoint) -> Bool)?
  var onHideOverlay: (() -> Void)?
  var onSyncOverlayFrame: (() -> Void)?
  var openURLHandler: (URL) -> Void = { NSWorkspace.shared.open($0) }

  private var scrollObservers: [NSObjectProtocol] = []
  private var anchorObserver: NSObjectProtocol?
  private weak var observedAnchorView: NSView?
  private var lastAnchorTopInWindow: CGFloat?

  deinit {
    let center = NotificationCenter.default
    for token in scrollObservers { center.removeObserver(token) }
    if let anchorObserver { center.removeObserver(anchorObserver) }
  }

  func setSlashPopupVisible(_ visible: Bool) {
    guard isSlashPopupVisible != visible else { return }
    isSlashPopupVisible = visible
    if visible {
      clearAll()
    }
  }

  @discardableResult
  func updateHover(
    owner: HarnessInlineLinkTextView,
    link: HarnessInlineLinkPayload,
    windowPoint: NSPoint
  ) -> Bool {
    guard !isSlashPopupVisible, NSEvent.pressedMouseButtons == 0, canShowLinkHover() else {
      clearAll()
      return false
    }
    if let onApplyOverlay, !onApplyOverlay(link.url.absoluteString, windowPoint) {
      clearAll()
      return false
    }
    let ownerChanged = activeOwner !== owner
    if ownerChanged {
      activeOwner?.setHoveredLinkId(nil)
      stopDynamicObservers()
    }
    activeOwner = owner
    activeLink = link
    owner.setHoveredLinkId(link.id)
    if ownerChanged {
      startDynamicObservers(for: owner)
    }
    return true
  }

  func clearHover(owner: HarnessInlineLinkTextView, detaching: Bool = false) {
    guard activeOwner === owner else { return }
    clearAll(detaching: detaching)
  }

  func clearAll(detaching: Bool = false) {
    let previousOwner = activeOwner
    let wasActive = previousOwner != nil || activeLink != nil
    activeOwner = nil
    activeLink = nil
    stopDynamicObservers()
    previousOwner?.setHoveredLinkId(nil)
    onHideOverlay?()
    if wasActive {
      restoreCursorAfterClear(previousOwner: previousOwner, detaching: detaching)
    }
  }

  /// ホバー中リンクの可視性・ポインタ所有・当たり一致を再検証し、一致していればオーバーレイ枠を同期して維持する。
  /// 過去ターン閲覧中の末尾追記などでポインタ下のリンクが変わらない場合はホバーを消さない。
  func revalidateActiveHover() {
    guard activeOwner != nil || activeLink != nil else { return }
    guard let owner = activeOwner, let link = activeLink else {
      clearAll()
      return
    }
    onSyncOverlayFrame?()
    guard let window = owner.window, window.isKeyWindow, !owner.isHiddenOrHasHiddenAncestor,
      canShowLinkHover()
    else {
      clearAll()
      return
    }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    let localPoint = owner.convert(windowPoint, from: nil)
    let visibleBounds = owner.bounds.intersection(owner.visibleRect)
    guard !visibleBounds.isNull, !visibleBounds.isEmpty, visibleBounds.contains(localPoint),
      owner.ownsPointer(at: windowPoint),
      owner.linkHit(at: localPoint)?.id == link.id
    else {
      clearAll()
      return
    }
    if let onApplyOverlay, !onApplyOverlay(link.url.absoluteString, windowPoint) {
      clearAll()
    }
  }

  func openURL(_ url: URL) {
    openURLHandler(url)
  }

  // MARK: - Dynamic Observers (Active Hover Only)

  private func startDynamicObservers(for owner: HarnessInlineLinkTextView) {
    let center = NotificationCenter.default
    var current = owner.superview
    while let view = current {
      if let scrollView = view as? NSScrollView {
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        let token = center.addObserver(
          forName: NSView.boundsDidChangeNotification,
          object: clipView,
          queue: nil
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.clearAll() }
        }
        scrollObservers.append(token)
      }
      current = view.superview
    }

    if let anchor = streamAnchorView() {
      observedAnchorView = anchor
      anchor.postsFrameChangedNotifications = true
      lastAnchorTopInWindow = anchorTopInWindow(anchor)
      anchorObserver = center.addObserver(
        forName: NSView.frameDidChangeNotification,
        object: anchor,
        queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleStreamAnchorFrameDidChange() }
      }
    }
  }

  private func stopDynamicObservers() {
    let center = NotificationCenter.default
    for token in scrollObservers {
      center.removeObserver(token)
    }
    scrollObservers.removeAll()
    if let anchorObserver {
      center.removeObserver(anchorObserver)
      self.anchorObserver = nil
    }
    observedAnchorView = nil
    lastAnchorTopInWindow = nil
  }

  private func anchorTopInWindow(_ anchor: NSView) -> CGFloat? {
    guard anchor.window != nil else { return nil }
    return anchor.convert(anchor.bounds, to: nil).maxY
  }

  private func handleStreamAnchorFrameDidChange() {
    guard let anchor = observedAnchorView, activeOwner != nil, activeLink != nil else {
      clearAll()
      return
    }
    guard let top = anchorTopInWindow(anchor) else {
      clearAll()
      return
    }
    if let previousTop = lastAnchorTopInWindow, abs(top - previousTop) > 0.5 {
      clearAll()
      return
    }
    lastAnchorTopInWindow = top
    revalidateActiveHover()
  }

  private func restoreCursorAfterClear(
    previousOwner: HarnessInlineLinkTextView?, detaching: Bool
  ) {
    guard let window = previousOwner?.window ?? hostWindow(), window.isKeyWindow else { return }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    if !detaching,
      canShowLinkHover(),
      let previousOwner,
      !previousOwner.isHiddenOrHasHiddenAncestor,
      previousOwner.ownsPointer(at: windowPoint)
    {
      NSCursor.iBeam.set()
    } else if NSCursor.current === NSCursor.pointingHand,
      let contentView = window.contentView
    {
      let pointInContent = contentView.convert(windowPoint, from: nil)
      if contentView.bounds.contains(pointInContent) {
        NSCursor.arrow.set()
        window.invalidateCursorRects(for: contentView)
      }
    }
  }
}
