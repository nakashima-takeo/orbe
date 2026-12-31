import Foundation
import SwiftUI

enum HarnessPopoverAnchorSlot: Hashable, CaseIterable {
  case card
  case model
  case effort
  case approvalPolicy
  case sessions
  case stash
  case usageFooter
}

enum HarnessPopoverAnchorKind: Equatable, Sendable {
  case model
  case effort
  case approvalPolicy
  case sessions
  case usage
  case stash
  case queue

  var triggerSlot: HarnessPopoverAnchorSlot {
    switch self {
    case .model: .model
    case .effort: .effort
    case .approvalPolicy: .approvalPolicy
    case .sessions: .sessions
    case .usage: .usageFooter
    case .stash: .stash
    case .queue: .card
    }
  }

  var preferredWidth: CGFloat {
    switch self {
    case .model: Theme.Layout.harnessPopoverModelWidth
    case .effort: Theme.Layout.harnessPopoverEffortWidth
    case .approvalPolicy: Theme.Layout.harnessPopoverApprovalWidth
    case .sessions: Theme.Layout.harnessPopoverSessionsWidth
    case .usage: Theme.Layout.harnessPopoverUsageWidth
    case .stash: Theme.Layout.harnessPopoverStashWidth
    case .queue: Theme.Layout.harnessPopoverQueueWidth
    }
  }

  var minHeight: CGFloat {
    self == .stash ? Theme.Layout.harnessPopoverStashMinHeight : 0
  }

  var isTrailingAligned: Bool {
    switch self {
    case .usage, .queue: true
    case .model, .effort, .approvalPolicy, .sessions, .stash: false
    }
  }
}

enum HarnessPopoverPlacement: Equatable, Sendable {
  case above
  case below
}

struct HarnessPopoverCardGeometry: Equatable {
  let rect: CGRect
  let placement: HarnessPopoverPlacement
}

struct HarnessPopoverAnchorGeometry: Equatable, Sendable {
  let card: CGRect
  let trigger: CGRect?
  let placement: HarnessPopoverPlacement

  func offsetBy(_ origin: CGPoint) -> HarnessPopoverAnchorGeometry {
    HarnessPopoverAnchorGeometry(
      card: card.offsetBy(dx: origin.x, dy: origin.y),
      trigger: trigger?.offsetBy(dx: origin.x, dy: origin.y),
      placement: placement)
  }
}

extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
  static var harnessScreen: NamedCoordinateSpace { .named("harnessScreen") }
}

@MainActor
final class HarnessPopoverAnchorHost {
  private(set) var rects: [HarnessPopoverAnchorSlot: CGRect] = [:]
  private(set) var placement: HarnessPopoverPlacement = .above
  private(set) var trackedKind: HarnessPopoverAnchorKind?
  private var onTrackedChange: (() -> Void)?
  private var isNotifyScheduled = false

  var isTrackingActive: Bool { trackedKind != nil }

  func record(_ rect: CGRect, for slot: HarnessPopoverAnchorSlot) {
    guard rects[slot] != rect else { return }
    rects[slot] = rect
    guard let kind = trackedKind, slot == kind.triggerSlot else { return }
    scheduleNotify()
  }

  func recordCard(rect: CGRect, placement: HarnessPopoverPlacement) {
    guard rects[.card] != rect || self.placement != placement else { return }
    rects[.card] = rect
    self.placement = placement
    guard isTrackingActive else { return }
    scheduleNotify()
  }

  func startTracking(_ kind: HarnessPopoverAnchorKind, onChange: @escaping () -> Void) {
    trackedKind = kind
    onTrackedChange = onChange
  }

  func stopTracking() {
    trackedKind = nil
    onTrackedChange = nil
  }

  func geometry(for kind: HarnessPopoverAnchorKind) -> HarnessPopoverAnchorGeometry? {
    guard let card = rects[.card] else { return nil }
    return HarnessPopoverAnchorGeometry(
      card: card, trigger: rects[kind.triggerSlot], placement: placement)
  }

  private func scheduleNotify() {
    guard !isNotifyScheduled else { return }
    isNotifyScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.isNotifyScheduled = false
      self.onTrackedChange?()
    }
  }
}

extension View {
  func harnessPopoverCardAnchor(
    placement: HarnessPopoverPlacement,
    in host: HarnessPopoverAnchorHost
  ) -> some View {
    onGeometryChange(for: HarnessPopoverCardGeometry.self) { proxy in
      HarnessPopoverCardGeometry(rect: proxy.frame(in: .harnessScreen), placement: placement)
    } action: { geometry in
      host.recordCard(rect: geometry.rect, placement: geometry.placement)
    }
  }

  func harnessPopoverAnchor(
    _ slot: HarnessPopoverAnchorSlot,
    in host: HarnessPopoverAnchorHost
  ) -> some View {
    onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .harnessScreen)
    } action: { rect in
      host.record(rect, for: slot)
    }
  }
}

struct HarnessPopoverFrame: Equatable {
  let x: CGFloat
  let width: CGFloat
  let edgeY: CGFloat
  let maxHeight: CGFloat
  let placement: HarnessPopoverPlacement

  var frameMinY: CGFloat { placement == .above ? edgeY - maxHeight : edgeY }
}

enum HarnessPopoverLayout {
  static func compute(
    kind: HarnessPopoverAnchorKind,
    preferredWidth: CGFloat? = nil,
    anchor: HarnessPopoverAnchorGeometry,
    windowSize: CGSize,
    topSafeInset: CGFloat
  ) -> HarnessPopoverFrame {
    let card = anchor.card
    let windowInset = Theme.Layout.harnessPopoverWindowInset
    let cardInset =
      kind == .usage ? Theme.Layout.harnessPopoverUsageInset : Theme.Layout.harnessPopoverCardInset
    let minWidth = Theme.Layout.harnessPopoverMinWidth
    let width = min(
      preferredWidth ?? kind.preferredWidth,
      max(minWidth, card.width - cardInset * 2),
      max(minWidth, windowSize.width - windowInset * 2))

    var x: CGFloat
    if kind.isTrailingAligned {
      x = card.maxX - cardInset - width
    } else {
      let desired = anchor.trigger?.minX ?? card.minX + cardInset
      let lower = card.minX + cardInset
      let upper = max(lower, card.maxX - cardInset - width)
      x = min(max(desired, lower), upper)
    }
    x = min(max(x, windowInset), max(windowInset, windowSize.width - windowInset - width))

    let gap =
      kind == .usage ? Theme.Layout.harnessPopoverFooterGap : Theme.Layout.harnessPopoverCardGap
    let reference = kind == .usage ? (anchor.trigger ?? card) : card
    switch anchor.placement {
    case .above:
      let top = windowSize.height < 140 ? Theme.Space.step : topSafeInset
      let above = reference.minY - gap
      let edge =
        kind.minHeight > 0
        ? max(above, min(top + kind.minHeight, windowSize.height - windowInset)) : above
      return HarnessPopoverFrame(
        x: x, width: width, edgeY: edge, maxHeight: max(0, edge - top), placement: .above)
    case .below:
      let edge = reference.maxY + gap
      return HarnessPopoverFrame(
        x: x, width: width, edgeY: edge,
        maxHeight: max(0, windowSize.height - windowInset - edge), placement: .below)
    }
  }

  static func fallbackAnchor(
    windowSize: CGSize,
    placement: HarnessPopoverPlacement
  ) -> HarnessPopoverAnchorGeometry {
    let width = min(
      Theme.Layout.harnessStreamMaxWidth,
      max(0, windowSize.width - Theme.Layout.harnessStreamPadX * 2))
    let height: CGFloat = 96
    let minY: CGFloat =
      placement == .above
      ? max(0, windowSize.height - Theme.Layout.harnessComposerOuterPadBottom - height)
      : max(0, (windowSize.height - height) / 2)
    let card = CGRect(x: (windowSize.width - width) / 2, y: minY, width: width, height: height)
    return HarnessPopoverAnchorGeometry(card: card, trigger: nil, placement: placement)
  }
}
