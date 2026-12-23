import Foundation
import SwiftUI

/// ハーネス画面内でポップオーバーの位置決めに使う矩形の置き場。
enum HarnessPopoverAnchorSlot: Hashable, CaseIterable {
  case card
  case model
  case approvalPolicy
  case sessions
  case stash
  case usageFooter
}

/// カード直結ポップオーバーの種別。
enum HarnessPopoverAnchorKind: Equatable, Sendable {
  case model
  case approvalPolicy
  case sessions
  case usage
  case stash

  var triggerSlot: HarnessPopoverAnchorSlot {
    switch self {
    case .model: .model
    case .approvalPolicy: .approvalPolicy
    case .sessions: .sessions
    case .usage: .usageFooter
    case .stash: .stash
    }
  }

  var preferredWidth: CGFloat {
    switch self {
    case .model: Theme.Layout.harnessPopoverModelWidth
    case .approvalPolicy: Theme.Layout.harnessPopoverApprovalWidth
    case .sessions: Theme.Layout.harnessPopoverSessionsWidth
    case .usage: Theme.Layout.harnessPopoverUsageWidth
    case .stash: Theme.Layout.harnessPopoverStashWidth
    }
  }

  /// カードの上の余白が足りないときも保つ器の高さ。
  var minHeight: CGFloat {
    self == .stash ? Theme.Layout.harnessPopoverStashMinHeight : 0
  }
}

/// ポップオーバーをカードの上下どちらへ出すか。通常のストリームは上、0 ターン目の中央カードは下。
enum HarnessPopoverPlacement: Equatable, Sendable {
  case above
  case below
}

/// カード外枠の矩形と、そのカードに対するポップオーバーの配置（同じレイアウトパスで組で記録する）。
struct HarnessPopoverCardGeometry: Equatable {
  let rect: CGRect
  let placement: HarnessPopoverPlacement
}

/// ウィンドウ座標（左上原点）でのカード外枠とトリガーの矩形。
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

/// ハーネス画面の座標空間（`HarnessTabScreenView` のルート）の名前。
extension CoordinateSpaceProtocol where Self == NamedCoordinateSpace {
  static var harnessScreen: NamedCoordinateSpace { .named("harnessScreen") }
}

/// ハーネス画面内の矩形を記録し、ポップオーバー表示中だけ変化を通知する。
/// 記録は SwiftUI の再評価を起こさない（観測対象外のプレーンなクラス）。通知は main キューで 1 回へ畳む。
@MainActor
final class HarnessPopoverAnchorHost {
  private(set) var rects: [HarnessPopoverAnchorSlot: CGRect] = [:]
  /// カードに対する配置（ドラフトの中央カードは `.below`）。カード矩形と組で更新する。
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

  /// カード外枠と配置を同時に記録する（矩形と配置の世代を食い違わせない）。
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

  /// 画面座標でのアンカー。カード外枠が未記録なら `nil`。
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
  /// ハーネス画面の座標空間でのカード外枠の矩形と配置を `host` へ記録する。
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

  /// ハーネス画面の座標空間での自身の矩形を `host` へ記録する。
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

/// ポップオーバーの配置結果（ウィンドウ座標）。`edgeY` は `.above` なら下端、`.below` なら上端。
struct HarnessPopoverFrame: Equatable {
  let x: CGFloat
  let width: CGFloat
  let edgeY: CGFloat
  let maxHeight: CGFloat
  let placement: HarnessPopoverPlacement

  /// 高さ `maxHeight` の配置枠の上端。
  var frameMinY: CGFloat { placement == .above ? edgeY - maxHeight : edgeY }
}

/// カード直結ポップオーバーの純粋な配置計算。
enum HarnessPopoverLayout {
  static func compute(
    kind: HarnessPopoverAnchorKind,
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
      kind.preferredWidth,
      max(minWidth, card.width - cardInset * 2),
      max(minWidth, windowSize.width - windowInset * 2))

    var x: CGFloat
    if kind == .usage {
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
      // 最小の高さに足りない分だけ、下端をカードへ重ねる（窓の外へは出さない）。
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

  /// アンカー未取得時の安全な仮置き（下部中央の 740pt カード）。透明幕だけが残る状態を防ぐ。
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
