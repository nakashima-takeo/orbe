import AppKit

/// ハーネス面の Markdown リンク通常ホバー（ヒット判定・下線強調・動的 `NSClipView` スクロール監視・
/// AppKit 一本化カーソル制御・共通 `LinkHoverOverlay` 駆動）を統括するコントローラ。
@MainActor final class HarnessLinkHoverController {
  private struct WeakAnchor {
    weak var view: HarnessLinkHitAnchorView?
  }

  private weak var hostView: HarnessTabHostView?
  private var anchors: [ObjectIdentifier: WeakAnchor] = [:]
  private weak var activeAnchor: HarnessLinkHitAnchorView?
  private var activeLinkGroupId: Int?
  private var activeURL: String?
  private var clipViewObservers: [NSObjectProtocol] = []
  private var isTurnSpineHovered = false
  private var streamViewportSwiftUIRect: CGRect?
  private var revalidationScheduled = false
  private var needsCursorRestoreIfPointingHand = false

  var currentWindowMouseLocation: (NSWindow) -> NSPoint = {
    $0.mouseLocationOutsideOfEventStream
  }

  var isHoveringLink: Bool { activeAnchor != nil && activeURL != nil }
  var hoveredURL: String? { activeURL }
  var observedClipViewCount: Int { clipViewObservers.count }

  func attach(to hostView: HarnessTabHostView) {
    self.hostView = hostView
  }

  func register(_ anchor: HarnessLinkHitAnchorView) {
    let key = ObjectIdentifier(anchor)
    anchors[key] = WeakAnchor(view: anchor)
    anchor.storage.onRectsUpdated = { [weak self, weak anchor] in
      guard let self, let anchor else { return }
      self.anchorRectsDidUpdate(anchor)
    }
  }

  func unregister(_ anchor: HarnessLinkHitAnchorView) {
    anchors.removeValue(forKey: ObjectIdentifier(anchor))
    anchor.storage.onRectsUpdated = nil
    if activeAnchor === anchor {
      clear(restoreCursor: true)
    }
  }

  func anchorDidDetach(_ anchor: HarnessLinkHitAnchorView) {
    if activeAnchor === anchor {
      clear(restoreCursor: true)
    }
  }

  func updateStreamViewportRect(_ swiftUIRect: CGRect) {
    guard streamViewportSwiftUIRect != swiftUIRect else { return }
    streamViewportSwiftUIRect = swiftUIRect
    hostView?.syncLinkHoverOverlayFrame()
    if isHoveringLink {
      scheduleRevalidation()
    }
  }

  func setTurnSpineHovered(_ hovered: Bool) {
    guard isTurnSpineHovered != hovered else { return }
    isTurnSpineHovered = hovered
    if hovered {
      clear(restoreCursor: true)
    }
  }

  /// SwiftUI `.harnessScreen` 座標のストリーム矩形を `HarnessTabHostView`（非 flipped）座標へ変換する。
  func resolvedStreamViewportRect(in hostView: HarnessTabHostView) -> NSRect {
    guard let rect = streamViewportSwiftUIRect, !rect.isNull, !rect.isEmpty else {
      return .zero
    }
    let converted = NSRect(
      x: rect.minX,
      y: hostView.bounds.height - rect.maxY,
      width: rect.width,
      height: rect.height
    )
    let clipped = converted.intersection(hostView.bounds)
    return clipped.isNull ? .zero : clipped
  }

  func handlePointerMove(at windowPoint: NSPoint, duringPointerEvent: Bool = true) {
    guard let hostView, let window = hostView.window, canTrackHover(in: hostView, window: window)
    else {
      clear(restoreCursor: !duringPointerEvent)
      return
    }
    let viewportRect = resolvedStreamViewportRect(in: hostView)
    let hostPoint = hostView.convert(windowPoint, from: nil)
    guard !viewportRect.isEmpty, viewportRect.contains(hostPoint),
      let frontmost = window.contentView?.hitTest(windowPoint),
      frontmost === hostView || frontmost.isDescendant(of: hostView),
      !Self.isScrollerOrDescendant(frontmost),
      let matched = hitTestAnchors(at: windowPoint, in: window)
    else {
      clear(restoreCursor: !duringPointerEvent)
      return
    }
    applyHover(
      anchor: matched.anchor, hit: matched.hit, windowPoint: windowPoint,
      viewportRect: viewportRect, in: hostView)
  }

  func handleDidSendPointerEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDragged, .rightMouseDown:
      clear(restoreCursor: true)
    case .mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate:
      guard let hostView, let window = hostView.window else {
        clear(restoreCursor: false)
        return
      }
      let windowPoint =
        event.type == .mouseMoved
        ? event.locationInWindow
        : currentWindowMouseLocation(window)
      handlePointerMove(at: windowPoint, duringPointerEvent: true)
      if isHoveringLink {
        needsCursorRestoreIfPointingHand = false
        NSCursor.pointingHand.set()
      } else if needsCursorRestoreIfPointingHand {
        needsCursorRestoreIfPointingHand = false
        restoreDefaultCursor(at: windowPoint)
      }
    default:
      break
    }
  }

  func clear(restoreCursor: Bool = true) {
    let wasHovering = isHoveringLink
    removeClipViewObservers()
    activeAnchor?.itemState.hoveredLinkGroupId = nil
    activeAnchor = nil
    activeLinkGroupId = nil
    activeURL = nil
    hostView?.hideLinkHoverOverlay()
    if wasHovering {
      if restoreCursor {
        needsCursorRestoreIfPointingHand = false
        restoreDefaultCursor()
      } else {
        needsCursorRestoreIfPointingHand = true
      }
    }
  }

  func resetForClose() {
    clear(restoreCursor: true)
    anchors.removeAll()
    streamViewportSwiftUIRect = nil
    isTurnSpineHovered = false
  }

  private func canTrackHover(in hostView: HarnessTabHostView, window: NSWindow) -> Bool {
    guard window.isKeyWindow, !hostView.isHiddenOrHasHiddenAncestor,
      !hostView.isHostOverlayPresented(), !isTurnSpineHovered, NSEvent.pressedMouseButtons == 0
    else { return false }
    if let streamModel = hostView.streamModel {
      guard streamModel.screenMode.isStream, !streamModel.composer.isSlashPopupOpen else {
        return false
      }
    }
    return true
  }

  private func hitTestAnchors(
    at windowPoint: NSPoint, in window: NSWindow
  ) -> (anchor: HarnessLinkHitAnchorView, hit: HarnessLinkHitRect)? {
    var staleKeys: [ObjectIdentifier] = []
    var matched: (HarnessLinkHitAnchorView, HarnessLinkHitRect)?
    for (key, wrapper) in anchors {
      guard let anchor = wrapper.view else {
        staleKeys.append(key)
        continue
      }
      guard anchor.window === window, !anchor.isHiddenOrHasHiddenAncestor else { continue }
      let visible = anchor.bounds.intersection(anchor.visibleRect)
      guard !visible.isNull, !visible.isEmpty else { continue }
      let localPoint = anchor.convert(windowPoint, from: nil)
      guard visible.contains(localPoint), let hit = anchor.storage.hitTest(localPoint) else {
        continue
      }
      matched = (anchor, hit)
      break
    }
    for key in staleKeys { anchors.removeValue(forKey: key) }
    return matched
  }

  private func applyHover(
    anchor: HarnessLinkHitAnchorView,
    hit: HarnessLinkHitRect,
    windowPoint: NSPoint,
    viewportRect: NSRect,
    in hostView: HarnessTabHostView
  ) {
    if activeAnchor !== anchor {
      activeAnchor?.itemState.hoveredLinkGroupId = nil
      activeAnchor = anchor
      rewireClipViewObservers(for: anchor, inside: hostView)
    }
    if anchor.itemState.hoveredLinkGroupId != hit.linkGroupId {
      anchor.itemState.hoveredLinkGroupId = hit.linkGroupId
    }
    activeLinkGroupId = hit.linkGroupId
    activeURL = hit.url.absoluteString
    needsCursorRestoreIfPointingHand = false
    hostView.showLinkHoverOverlay(
      url: hit.url.absoluteString, windowPoint: windowPoint, viewportRect: viewportRect)
  }

  private func anchorRectsDidUpdate(_ anchor: HarnessLinkHitAnchorView) {
    guard activeAnchor === anchor else { return }
    scheduleRevalidation()
  }

  private func scheduleRevalidation() {
    guard !revalidationScheduled else { return }
    revalidationScheduled = true
    DispatchQueue.main.async { [weak self] in
      self?.revalidateActiveHover()
    }
  }

  private func revalidateActiveHover() {
    revalidationScheduled = false
    guard isHoveringLink, let window = hostView?.window else { return }
    handlePointerMove(at: currentWindowMouseLocation(window), duringPointerEvent: false)
  }

  private func rewireClipViewObservers(
    for anchor: HarnessLinkHitAnchorView, inside hostView: HarnessTabHostView
  ) {
    removeClipViewObservers()
    let center = NotificationCenter.default
    var cursor = anchor.superview
    while let current = cursor, current !== hostView {
      if let clipView = current as? NSClipView {
        if !clipView.postsBoundsChangedNotifications {
          clipView.postsBoundsChangedNotifications = true
        }
        let token = center.addObserver(
          forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.clear(restoreCursor: true) }
        }
        clipViewObservers.append(token)
      }
      cursor = current.superview
    }
  }

  private func removeClipViewObservers() {
    let center = NotificationCenter.default
    for observer in clipViewObservers { center.removeObserver(observer) }
    clipViewObservers.removeAll()
  }

  private func restoreDefaultCursor(at windowPoint: NSPoint? = nil) {
    guard let hostView, let window = hostView.window, window.isKeyWindow else { return }
    guard NSCursor.current === NSCursor.pointingHand else { return }
    let targetView = window.contentView ?? hostView
    let resolvedPoint = windowPoint ?? currentWindowMouseLocation(window)
    let point = targetView.convert(resolvedPoint, from: nil)
    guard targetView.bounds.contains(point) else { return }
    NSCursor.arrow.set()
    window.invalidateCursorRects(for: targetView)
  }

  private static func isScrollerOrDescendant(_ view: NSView) -> Bool {
    var cursor: NSView? = view
    while let current = cursor {
      if current is NSScroller { return true }
      cursor = current.superview
    }
    return false
  }
}

/// `HarnessTabHostView` 側のリンクホバーオーバーレイ管理（遅延マウント・配置同期・破棄）。
extension HarnessTabHostView {
  /// 所属ウィンドウのアップデート状態（`UpdateToastView` の表示有無参照用）。
  var updateState: UpdateState? {
    (window?.delegate as? WindowController)?.updateState
  }

  func clearHoveredLink() {
    linkHoverController.clear(restoreCursor: true)
  }

  func teardownLinkHover(forClose: Bool = false) {
    if forClose {
      linkHoverController.resetForClose()
    } else {
      linkHoverController.clear(restoreCursor: true)
    }
    linkHover?.removeFromSuperview()
    linkHover = nil
  }

  func handleDidSendPointerEvent(_ event: NSEvent) {
    linkHoverController.handleDidSendPointerEvent(event)
  }

  func syncLinkHoverOverlayFrame() {
    guard let linkHover else { return }
    let rect = linkHoverController.resolvedStreamViewportRect(in: self)
    if linkHover.frame != rect {
      linkHover.frame = rect
    }
  }

  func showLinkHoverOverlay(url: String, windowPoint: NSPoint, viewportRect: NSRect) {
    let overlay = ensureLinkHoverOverlay()
    if overlay.frame != viewportRect {
      overlay.frame = viewportRect
    }
    overlay.update(url: url, windowPoint: windowPoint)
    if overlay.isHidden { overlay.isHidden = false }
  }

  func hideLinkHoverOverlay() {
    linkHover?.clear()
    if let overlay = linkHover, !overlay.isHidden { overlay.isHidden = true }
  }

  private func ensureLinkHoverOverlay() -> LinkHoverOverlay {
    if let existing = linkHover { return existing }
    let overlay = LinkHoverOverlay(translucency: translucency, updateState: updateState)
    overlay.autoresizingMask = []
    overlay.frame = linkHoverController.resolvedStreamViewportRect(in: self)
    addSubview(overlay, positioned: .above, relativeTo: installedContentView)
    linkHover = overlay
    return overlay
  }
}
