import AppKit
import SwiftUI

/// ブリード領域（インラインコードチップ・下線・キャレット）を親の論理寸法へ漏らさず
/// 子ビューの `bounds` 内へ収容する SwiftUI `Layout`。
struct HarnessBleedLayout: Layout {
  let bleed: HarnessSelectableTextView.Bleed

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let childProposal = ProposedViewSize(
      width: proposal.width.map { $0 + bleed.leading + bleed.trailing },
      height: proposal.height.map { $0 + bleed.top + bleed.bottom }
    )
    let childSize = subview.sizeThatFits(childProposal)
    return CGSize(
      width: max(0, childSize.width - bleed.leading - bleed.trailing),
      height: max(0, childSize.height - bleed.top - bleed.bottom)
    )
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let subview = subviews.first else { return }
    let childSize = ProposedViewSize(
      width: bounds.width + bleed.leading + bleed.trailing,
      height: bounds.height + bleed.top + bleed.bottom
    )
    subview.place(
      at: CGPoint(x: bounds.minX - bleed.leading, y: bounds.minY - bleed.top),
      proposal: childSize
    )
  }
}

/// インライン本文用の読み取り専用 `NSTextView`。
/// リンクあり段落のみ `NSTrackingArea` を登録し、通常ホバー強調・指カーソル・4pt スロップクリック＆ドラッグ選択を担う。
final class HarnessInlineLinkTextView: HarnessSelectableTextView {
  private struct PendingLinkPress {
    let link: HarnessInlineLinkPayload
    let downPointInWindow: NSPoint
    let downPointInView: NSPoint
  }

  private static let dragSlop: CGFloat = 4.0
  private static let selectionModifiers: NSEvent.ModifierFlags = [.shift, .option, .control]

  weak var linkHoverController: HarnessLinkHoverController?
  var fileLinks: HarnessFileLinkContext?

  private(set) var hasLinks = false
  private var linkTrackingArea: NSTrackingArea?
  private var pendingLinkPress: PendingLinkPress?
  private var linkDragAnchor: Int?

  /// 通常単発のリンク押下配送中だけ AppKit による自動 `makeFirstResponder` を抑止し、
  /// コンポーザー入力欄などの焦点を奪わずに 4pt スロップ判定へ渡す。
  override var acceptsFirstResponder: Bool {
    if let event = (window as? OrbeWindow)?.dispatchingEvent,
      window?.firstResponder !== self,
      singlePlainLinkHit(for: event) != nil
    {
      return false
    }
    return super.acceptsFirstResponder
  }

  func setHasLinks(_ next: Bool) {
    guard hasLinks != next else { return }
    hasLinks = next
    if !next {
      cancelPendingLinkInteraction()
      linkHoverController?.clearHover(owner: self)
    }
    updateTrackingAreas()
    window?.invalidateCursorRects(for: self)
  }

  func setHoveredLinkId(_ next: Int?) {
    guard harnessLayoutManager.hoveredLinkId != next else { return }
    let previous = harnessLayoutManager.hoveredLinkId
    harnessLayoutManager.hoveredLinkId = next
    invalidateLinkRegions(ids: [previous, next].compactMap { $0 })
  }

  func cancelPendingLinkInteraction() {
    pendingLinkPress = nil
    linkDragAnchor = nil
  }

  func linkHit(at localPoint: NSPoint) -> HarnessInlineLinkPayload? {
    guard hasLinks, let container = textContainer else { return nil }
    return harnessLayoutManager.linkHit(
      at: localPoint, in: container, origin: textContainerOrigin)
  }

  func ownsPointer(at windowPoint: NSPoint) -> Bool {
    guard let front = window?.contentView?.hitTest(windowPoint) else { return false }
    return front === self || front.isDescendant(of: self)
  }

  override func isPointInInteractiveArea(_ localPoint: NSPoint) -> Bool {
    if logicalBounds.contains(localPoint) { return true }
    if linkHit(at: localPoint) != nil { return true }
    if let container = textContainer {
      let chips = harnessLayoutManager.codeChipRects(in: container, origin: textContainerOrigin)
      if chips.contains(where: { $0.contains(localPoint) }) { return true }
    }
    return false
  }

  // MARK: - Tracking Areas & Cursor

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = linkTrackingArea {
      removeTrackingArea(existing)
      linkTrackingArea = nil
    }
    guard hasLinks else { return }
    let area = NSTrackingArea(
      rect: .zero,
      options: [
        .cursorUpdate, .mouseMoved, .mouseEnteredAndExited,
        .activeInKeyWindow, .inVisibleRect,
      ],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    linkTrackingArea = area
    if linkHoverController?.activeOwner === self {
      linkHoverController?.revalidateActiveHover()
    }
  }

  override func resetCursorRects() {
    if hasLinks { return }
    super.resetCursorRects()
  }

  override func mouseEntered(with event: NSEvent) {
    evaluatePointerHover(at: event.locationInWindow)
  }

  override func mouseMoved(with event: NSEvent) {
    evaluatePointerHover(at: event.locationInWindow)
  }

  override func cursorUpdate(with event: NSEvent) {
    guard hasLinks else {
      super.cursorUpdate(with: event)
      return
    }
    evaluatePointerHover(at: event.locationInWindow)
  }

  override func mouseExited(with event: NSEvent) {
    linkHoverController?.clearHover(owner: self)
  }

  // MARK: - Click / Drag Slop & Interruptions

  override func mouseDown(with event: NSEvent) {
    cancelPendingLinkInteraction()
    let localPoint = convert(event.locationInWindow, from: nil)
    if let hit = singlePlainLinkHit(for: event) {
      pendingLinkPress = PendingLinkPress(
        link: hit,
        downPointInWindow: event.locationInWindow,
        downPointInView: localPoint
      )
      return
    }
    linkHoverController?.clearAll()
    super.mouseDown(with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    let currentLocal = convert(event.locationInWindow, from: nil)
    if let press = pendingLinkPress {
      let dx = event.locationInWindow.x - press.downPointInWindow.x
      let dy = event.locationInWindow.y - press.downPointInWindow.y
      if hypot(dx, dy) < Self.dragSlop {
        return
      }
      pendingLinkPress = nil
      linkHoverController?.clearAll()
      NSCursor.iBeam.set()
      window?.makeFirstResponder(self)
      let anchor = characterIndexForInsertion(at: press.downPointInView)
      linkDragAnchor = anchor
      updateLinkDragSelection(anchor: anchor, to: currentLocal, event: event)
      return
    }
    if let anchor = linkDragAnchor {
      updateLinkDragSelection(anchor: anchor, to: currentLocal, event: event)
      return
    }
    super.mouseDragged(with: event)
  }

  override func mouseUp(with event: NSEvent) {
    if let press = pendingLinkPress {
      pendingLinkPress = nil
      linkHoverController?.clearAll()
      let upLocal = convert(event.locationInWindow, from: nil)
      if linkHit(at: upLocal)?.id == press.link.id {
        openLink(press.link.target)
      }
      return
    }
    if linkDragAnchor != nil {
      linkDragAnchor = nil
      return
    }
    super.mouseUp(with: event)
  }

  override func rightMouseDown(with event: NSEvent) {
    cancelPendingLinkInteraction()
    linkHoverController?.clearAll()
    super.rightMouseDown(with: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    cancelPendingLinkInteraction()
    linkHoverController?.clearAll()
    return super.menu(for: event)
  }

  override func linkMenuItems(at localPoint: NSPoint) -> [ActionMenu.Item] {
    guard let target = linkHit(at: localPoint)?.target else { return [] }
    let labels: (open: L10nKey, copy: L10nKey)
    let copied: String
    switch target {
    case .web(let url):
      labels = (.linkOpen, .linkCopy)
      copied = url.absoluteString
    case .file(let path, _):
      let opensInEditor =
        if case .allow(.text) = UntrustedLink(localPath: path).decision { true } else { false }
      labels = (
        opensInEditor ? .harnessLinkOpenInEditor : .harnessActionOpen, .harnessLinkCopyPath
      )
      copied = path
    }
    return [
      ActionMenu.Item(localization.string(labels.open), true) { [weak self] in
        self?.openLink(target)
      },
      ActionMenu.Item(localization.string(labels.copy), true) { AppPasteboard.copy(copied) },
    ]
  }

  override func scrollWheel(with event: NSEvent) {
    linkHoverController?.clearAll()
    super.scrollWheel(with: event)
  }

  override func resignFirstResponder() -> Bool {
    cancelPendingLinkInteraction()
    return super.resignFirstResponder()
  }

  override func viewDidHide() {
    super.viewDidHide()
    cancelPendingLinkInteraction()
    linkHoverController?.clearHover(owner: self)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      cancelPendingLinkInteraction()
      linkHoverController?.clearHover(owner: self, detaching: true)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  // MARK: - Private Helpers

  private func openLink(_ target: HarnessInlineLinkTarget) {
    switch target {
    case .web(let url):
      if let controller = linkHoverController {
        controller.openURL(url)
      } else {
        NSWorkspace.shared.open(url)
      }
    case .file(let path, let lines):
      fileLinks?.open(HarnessFileOpenRequest(path: path, position: lines.map { .lines($0) }))
    }
  }

  private func singlePlainLinkHit(for event: NSEvent) -> HarnessInlineLinkPayload? {
    guard hasLinks,
      event.type == .leftMouseDown,
      event.clickCount == 1,
      event.modifierFlags.isDisjoint(with: Self.selectionModifiers)
    else { return nil }
    let localPoint = convert(event.locationInWindow, from: nil)
    return linkHit(at: localPoint)
  }

  private func evaluatePointerHover(at windowPoint: NSPoint) {
    if NSEvent.pressedMouseButtons == 0 {
      if pendingLinkPress != nil || linkDragAnchor != nil {
        cancelPendingLinkInteraction()
      }
    } else {
      return
    }
    guard hasLinks, let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else {
      linkHoverController?.clearHover(owner: self)
      return
    }
    let localPoint = convert(windowPoint, from: nil)
    let visibleBounds = bounds.intersection(visibleRect)
    guard !visibleBounds.isNull, !visibleBounds.isEmpty, visibleBounds.contains(localPoint) else {
      linkHoverController?.clearHover(owner: self)
      return
    }
    guard ownsPointer(at: windowPoint) else {
      linkHoverController?.clearHover(owner: self)
      return
    }
    if let hit = linkHit(at: localPoint) {
      let accepted =
        linkHoverController?.updateHover(owner: self, link: hit, windowPoint: windowPoint) ?? false
      if accepted {
        NSCursor.pointingHand.set()
      } else {
        NSCursor.iBeam.set()
      }
    } else {
      linkHoverController?.clearHover(owner: self)
      NSCursor.iBeam.set()
    }
  }

  private func updateLinkDragSelection(anchor: Int, to localPoint: NSPoint, event: NSEvent) {
    let current = characterIndexForInsertion(at: localPoint)
    let start = min(anchor, current)
    let length = abs(current - anchor)
    setSelectedRange(NSRange(location: start, length: length))
    autoscroll(with: event)
  }

  private func invalidateLinkRegions(ids: [Int]) {
    guard let container = textContainer else {
      needsDisplay = true
      return
    }
    var dirty: NSRect?
    for id in ids {
      if let rect = harnessLayoutManager.boundingRectForLink(
        id: id, in: container, origin: textContainerOrigin)
      {
        dirty = dirty.map { $0.union(rect) } ?? rect
      }
    }
    if let dirty {
      setNeedsDisplay(dirty.insetBy(dx: -4, dy: -4))
    } else {
      needsDisplay = true
    }
  }
}
