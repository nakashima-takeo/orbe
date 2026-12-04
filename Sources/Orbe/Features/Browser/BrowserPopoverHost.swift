import AppKit
import SwiftUI

/// `BrowserLayerView.belowBar` 内に 1 つだけ表示されるビュー内ポップオーバーの状態。
/// `NSPopover` / `NSAlert` を使わず、`ScreenIsolation` と `visual-check` を構造上守る。
enum BrowserPopoverState: Equatable {
  case profile
  case createSpace
  case editSpace(UUID, confirmingDelete: Bool)
  case moreMenu
  case downloads
}

/// ビュー内ポップオーバーの観測モデルと一方向コールバック。
@Observable final class BrowserPopoverModel {
  var state: BrowserPopoverState?
  @ObservationIgnored var canFocusFormInput: () -> Bool = { true }
  @ObservationIgnored var onBeforeFormUnmount: () -> Void = {}
  @ObservationIgnored var onDismiss: () -> Void = {}
  let moreMenuActions = BrowserMoreMenuActions()
  let downloadsActions = BrowserDownloadsActions()
}

/// `belowBar` 全面を覆うポップオーバーオーバーレイ。
/// 外側クリックを透明背面層で吸収して閉じ、カード幅・高さを `belowBar` 内側へクランプする。
struct BrowserPopoverOverlayRoot: View {
  let model: BrowserPopoverModel
  let session: BrowserSession
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver

  private struct Placement {
    let alignment: Alignment
    let leadingPadding: CGFloat
    let trailingPadding: CGFloat
    let width: CGFloat
    let maxHeight: CGFloat
    let topPadding: CGFloat
    let bottomPadding: CGFloat

    init(for state: BrowserPopoverState, in container: CGSize) {
      let inset = Theme.Layout.browserPopoverInset
      let maxWidth = max(0, container.width - inset * 2)
      switch state {
      case .profile:
        alignment = .topLeading
        leadingPadding = inset
        trailingPadding = 0
        width = min(Theme.Layout.browserPopoverProfileWidth, maxWidth)
        topPadding = Theme.Layout.browserPopoverHeaderY
        bottomPadding = 0
        maxHeight = max(0, container.height - topPadding - inset)
      case .createSpace, .editSpace:
        alignment = .bottomLeading
        leadingPadding = inset
        trailingPadding = 0
        width = min(Theme.Layout.browserPopoverSpaceWidth, maxWidth)
        topPadding = 0
        bottomPadding = Theme.Layout.browserPopoverBottomOffset
        maxHeight = max(0, container.height - bottomPadding - inset)
      case .moreMenu:
        alignment = .topTrailing
        leadingPadding = 0
        trailingPadding = inset
        width = min(Theme.Layout.browserPopoverMoreWidth, maxWidth)
        topPadding = Theme.Layout.browserPopoverTopOffset
        bottomPadding = 0
        maxHeight = max(0, container.height - topPadding - inset)
      case .downloads:
        alignment = .topTrailing
        leadingPadding = 0
        trailingPadding = inset
        width = min(Theme.Layout.browserPopoverDownloadsWidth, maxWidth)
        topPadding = Theme.Layout.browserPopoverTopOffset
        bottomPadding = 0
        maxHeight = max(0, container.height - topPadding - inset)
      }
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let placement = model.state.map { Placement(for: $0, in: proxy.size) }
      ZStack(alignment: placement?.alignment ?? .topLeading) {
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture { model.onDismiss() }

        if let state = model.state, let placement {
          popoverCard(for: state, placement: placement)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .environment(\.localization, localization)
    .environment(\.chromeFontResolver, fontResolver)
  }

  @ViewBuilder
  private func popoverCard(for state: BrowserPopoverState, placement: Placement) -> some View {
    switch state {
    case .profile:
      cardPanel(placement: placement) {
        BrowserProfilePopover(
          session: session, localization: localization,
          canFocusFormInput: model.canFocusFormInput,
          onBeforeFormUnmount: model.onBeforeFormUnmount, onDismiss: model.onDismiss)
      }

    case .createSpace:
      cardPanel(placement: placement) {
        BrowserSpacePopover(
          mode: .create, session: session, localization: localization,
          canFocusFormInput: model.canFocusFormInput,
          onDismiss: model.onDismiss)
      }

    case .editSpace(let spaceId, let confirmingDelete):
      cardPanel(placement: placement) {
        BrowserSpacePopover(
          mode: .edit(spaceId: spaceId, confirmingDelete: confirmingDelete),
          session: session, localization: localization,
          canFocusFormInput: model.canFocusFormInput,
          onRequestDeleteConfirm: { id in
            model.onBeforeFormUnmount()
            model.state = .editSpace(id, confirmingDelete: true)
          },
          onDismiss: model.onDismiss)
      }

    case .moreMenu:
      cardPanel(placement: placement) {
        BrowserMoreMenuPopover(
          session: session, localization: localization, actions: model.moreMenuActions)
      }

    case .downloads:
      cardPanel(placement: placement) {
        BrowserDownloadsPopover(
          manager: session.downloadManager,
          profileId: session.activeProfileId,
          localization: localization,
          actions: model.downloadsActions)
      }
    }
  }

  /// 単一ツリーの `ScrollView` を `BrowserMaxHeightLayout` 直下へ置き、
  /// 高さ境界跨ぎでのフォーム破棄・IME 消失を防ぎつつ自然高さフィットと狭小スクロールを両立する。
  private func cardPanel<Content: View>(
    placement: Placement, @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.browserPopoverRadius) {
      BrowserMaxHeightLayout(maxHeight: placement.maxHeight) {
        ScrollView(.vertical) {
          content()
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
      }
      .frame(width: placement.width)
    }
    .padding(.leading, placement.leadingPadding)
    .padding(.trailing, placement.trailingPadding)
    .padding(.top, placement.topPadding)
    .padding(.bottom, placement.bottomPadding)
  }
}

/// 子の自然高さを保ちつつ最大高さのみ `maxHeight` で上限するレイアウト。
/// `.frame(maxHeight:)` と異なり余剰スペースへ貪欲に膨張せず、超過時のみ `maxHeight` を提案する。
private struct BrowserMaxHeightLayout: Layout {
  let maxHeight: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let cap = proposal.height.map { min($0, maxHeight) } ?? maxHeight
    let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    if ideal.height <= cap { return ideal }
    return subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: cap))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(
      at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

/// ビュー内ポップオーバーの host。閉じている間は `isHidden = true` で `hitTest` に参加せず、
/// 表示中は背面余白での右クリック・スクロールが下層 WebView へ貫通するのを防ぐ。
final class BrowserPopoverHost: NSHostingView<BrowserPopoverOverlayRoot> {
  override var acceptsFirstResponder: Bool { false }
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {}
}
