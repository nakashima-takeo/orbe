import SwiftUI

/// ストリーム領域右端の発言ジャンプバー（横幅を消費しない `overlay`）。セグメント列・上下端の移動インジケータ・
/// 単一のホバー 2 行プレビューカードを描き、ホバーとタップは 1 本のヒット帯で同じ写像を共有する。
struct HarnessTurnSpineOverlayView: View {
  let spine: HarnessTurnSpineModel
  let isStaticPreview: Bool
  let onSelectTurn: (Int) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.harnessLinkHoverController) private var linkHoverController
  @State private var containerSize: CGSize = .zero
  @State private var hoveredTarget: HarnessTurnSpineLayout.Target?
  @State private var windowStart: Int?
  @State private var measuredCardHeight: CGFloat = 62
  @State private var shownPreview: Preview?

  private typealias Target = HarnessTurnSpineLayout.Target

  /// プレビューカードの中身（ターン、または上下端の隠れ件数）。
  enum Preview: Equatable {
    case turn(HarnessTurnSpineItem)
    case overflowAbove(hiddenCount: Int)
    case overflowBelow(hiddenCount: Int)
  }

  /// 1 回の描画で使う幾何とその算出元のスナップショット。描画側はモデルを直接読まずこれだけを参照し、
  /// 項目数の変化と子ビューの再評価が前後しても添字が食い違わないようにする。
  private struct Geometry {
    let items: [HarnessTurnSpineItem]
    let activeIndex: Int?
    let forcedIndex: Int?
    let layout: HarnessTurnSpineLayout
    let bandWidth: CGFloat
    let bandLeft: CGFloat
    let railTop: CGFloat
    let containerSize: CGSize
  }

  var body: some View {
    let geometry = currentGeometry
    ZStack(alignment: .topLeading) {
      Color.clear
        .allowsHitTesting(false)
      if let geometry {
        rail(geometry)
        previewCard(geometry)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: CGSize.self, of: \.size) { containerSize = $0 }
    .onChange(of: spine.sessionId) {
      windowStart = nil
      hoveredTarget = nil
    }
    .onChange(of: geometry?.layout.windowStart) { _, next in
      if let next, windowStart != next { windowStart = next }
    }
    .onChange(of: previewTarget(geometry)) { _, next in
      if let next { shownPreview = next }
    }
    .onChange(of: hoveredTarget != nil) { _, isHovered in
      linkHoverController?.setTurnSpineHovered(isHovered)
    }
    .onDisappear {
      linkHoverController?.setTurnSpineHovered(false)
    }
  }

  private var motion: Animation? {
    reduceMotion || isStaticPreview ? nil : .easeOut(duration: Theme.Motion.quick)
  }

  private var currentGeometry: Geometry? {
    let items = spine.items
    let size = containerSize
    guard items.count >= 2,
      size.width >= Theme.Layout.harnessTurnSpineMinContainerWidth,
      size.height >= Theme.Layout.harnessTurnSpineMinContainerHeight
    else { return nil }
    let forcedIndex = spine.forcedPreviewTurnId.flatMap { id in
      items.firstIndex { $0.id == id }
    }
    let activeIndex = spine.activeTurnIndex
    let layout = HarnessTurnSpineLayout.compute(
      items: items,
      activeIndex: activeIndex,
      previousWindowStart: windowStart,
      forcedPreviewIndex: forcedIndex,
      maxRailHeight: size.height - 2 * Theme.Layout.harnessTurnSpineVerticalMargin)
    guard !layout.slots.isEmpty else { return nil }
    let isCompact = size.width < Theme.Layout.harnessTurnSpineCompactWidthThreshold
    let bandWidth =
      Theme.Layout.harnessTurnSpineBarWidthHover
      + (isCompact
        ? Theme.Layout.harnessTurnSpineHitPadLeadingCompact
        : Theme.Layout.harnessTurnSpineHitPadLeading)
    return Geometry(
      items: items,
      activeIndex: activeIndex,
      forcedIndex: forcedIndex,
      layout: layout,
      bandWidth: bandWidth,
      bandLeft: size.width - Theme.Layout.harnessTurnSpineTrailingInset - bandWidth,
      railTop: ((size.height - layout.totalHeight) / 2).rounded(),
      containerSize: size)
  }

  /// プレビュー対象。静的プレビューの固定ターンを優先し、無ければホバー中のスロット。
  private func effectiveTarget(_ geometry: Geometry) -> Target? {
    geometry.forcedIndex.map { .turn($0) } ?? hoveredTarget
  }

  private func previewTarget(_ geometry: Geometry?) -> Preview? {
    guard let geometry, let target = effectiveTarget(geometry),
      geometry.layout.slot(for: target) != nil
    else { return nil }
    switch target {
    case .turn(let index):
      return geometry.items.indices.contains(index) ? .turn(geometry.items[index]) : nil
    case .overflowAbove(_, let hidden):
      return .overflowAbove(hiddenCount: hidden)
    case .overflowBelow(_, let hidden):
      return .overflowBelow(hiddenCount: hidden)
    }
  }

  // MARK: - レール

  private func rail(_ geometry: Geometry) -> some View {
    let layout = geometry.layout
    let target = effectiveTarget(geometry)
    return ZStack(alignment: .topTrailing) {
      ForEach(layout.slots, id: \.target) { slot in
        slotView(
          slot, geometry: geometry, isHovered: slot.target == target, isRailHovered: target != nil
        )
        .frame(width: geometry.bandWidth, height: slot.height, alignment: .trailing)
        .offset(y: slot.minY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(for: slot.target, items: geometry.items))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSelectTurn(slot.target.jumpIndex) }
      }
    }
    .frame(width: geometry.bandWidth, height: layout.totalHeight, alignment: .topTrailing)
    .contentShape(Rectangle())
    .onContinuousHover(coordinateSpace: .local) { phase in
      let next: Target? =
        switch phase {
        case .active(let point): layout.hitTarget(atLocalY: point.y)
        case .ended: nil
        }
      if hoveredTarget != next { hoveredTarget = next }
    }
    .gesture(
      SpatialTapGesture(coordinateSpace: .local).onEnded { value in
        if let hit = layout.hitTarget(atLocalY: value.location.y) {
          onSelectTurn(hit.jumpIndex)
        }
      }
    )
    .focusable(false)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(localization.string(.harnessTurnSpineRailLabel))
    .animation(motion, value: target)
    .animation(motion, value: geometry.activeIndex)
    .offset(x: geometry.bandLeft, y: geometry.railTop)
  }

  @ViewBuilder
  private func slotView(
    _ slot: HarnessTurnSpineLayout.Slot, geometry: Geometry, isHovered: Bool, isRailHovered: Bool
  ) -> some View {
    switch slot.target {
    case .turn(let index):
      let style = barStyle(
        geometry.items[index], isActive: index == geometry.activeIndex, isHovered: isHovered,
        isRailHovered: isRailHovered)
      Capsule()
        .fill(style.color)
        .frame(width: style.width)
    case .overflowAbove:
      overflowChevron(pointsUp: true, isHovered: isHovered)
    case .overflowBelow:
      overflowChevron(pointsUp: false, isHovered: isHovered)
    }
  }

  /// セグメントの幅と色。確認待ち＞稼働中＞現在位置＞失敗＞通常の優先順で 1 つに決める。
  private func barStyle(
    _ item: HarnessTurnSpineItem, isActive: Bool, isHovered: Bool, isRailHovered: Bool
  ) -> (width: CGFloat, color: Color) {
    let emphasized =
      isHovered
      ? Theme.Layout.harnessTurnSpineBarWidthHover : Theme.Layout.harnessTurnSpineBarWidthActive
    switch item.status {
    case .waiting: return (emphasized, Color.theme.stateWaiting)
    case .running: return (emphasized, Color.theme.stateWorking)
    case .normal, .failed, .cancelled: break
    }
    if isActive {
      return (emphasized, isHovered ? Color.theme.accentBright : Color.theme.accentPrimary)
    }
    if item.status == .failed { return (emphasized, Color.theme.danger) }
    if isHovered { return (Theme.Layout.harnessTurnSpineBarWidthHover, Color.theme.textPrimary) }
    return (
      Theme.Layout.harnessTurnSpineBarWidthIdle,
      isRailHovered ? Color.theme.harnessTurnTickHover : Color.theme.harnessTurnTickIdle
    )
  }

  /// 上下端の移動インジケータ（隠れたターンの方向を示す細い山形）。
  private func overflowChevron(pointsUp: Bool, isHovered: Bool) -> some View {
    let width = Theme.Layout.harnessTurnSpineOverflowHeight / 2
    return SpineChevron(pointsUp: pointsUp)
      .stroke(
        isHovered ? Color.theme.textPrimary : Color.theme.harnessTurnTickHover,
        style: StrokeStyle(lineWidth: Theme.Stroke.hairline, lineCap: .round, lineJoin: .round)
      )
      .frame(width: width, height: width / 2)
  }

  private func accessibilityLabel(for target: Target, items: [HarnessTurnSpineItem]) -> String {
    switch target {
    case .turn(let index):
      let excerpt = items.indices.contains(index) ? items[index].promptExcerpt : ""
      return localization.format(.harnessTurnSpineSegmentLabel, index + 1, excerpt)
    case .overflowAbove(_, let hidden):
      return localization.format(.harnessTurnSpineOverflowAbove, hidden)
    case .overflowBelow(_, let hidden):
      return localization.format(.harnessTurnSpineOverflowBelow, hidden)
    }
  }

  // MARK: - プレビューカード

  /// 単一のフロストガラスカード。マウント状態を保ったまま中身と位置だけを切り替え、ヒットを受けない。
  @ViewBuilder
  private func previewCard(_ geometry: Geometry) -> some View {
    let current = previewTarget(geometry)
    if let preview = current ?? shownPreview {
      let size = geometry.containerSize
      let margin = Theme.Layout.harnessTurnSpinePreviewTrailingGap
      let cardRight =
        size.width - Theme.Layout.harnessTurnSpineTrailingInset
        - Theme.Layout.harnessTurnSpineBarWidthHover - margin
      let cardWidth = min(
        Theme.Layout.harnessTurnSpinePreviewWidth,
        max(Theme.Layout.harnessTurnSpinePreviewMinWidth, cardRight - margin))
      let anchorY = previewAnchorY(geometry) ?? size.height / 2
      let half = measuredCardHeight / 2
      let centerY = min(
        max(anchorY, margin + half), max(margin + half, size.height - margin - half))
      HarnessTurnSpinePreviewCard(preview: preview, width: cardWidth)
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { measuredCardHeight = $0 }
        .offset(x: cardRight - cardWidth, y: (centerY - half).rounded())
        .opacity(current == nil ? 0 : 1)
        .animation(motion, value: current == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }

  private func previewAnchorY(_ geometry: Geometry) -> CGFloat? {
    guard let target = effectiveTarget(geometry), let slot = geometry.layout.slot(for: target)
    else {
      return nil
    }
    return geometry.railTop + slot.midY
  }
}

/// 上下端の移動インジケータの山形。
private struct SpineChevron: Shape {
  let pointsUp: Bool

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let tipY = pointsUp ? rect.minY : rect.maxY
    let baseY = pointsUp ? rect.maxY : rect.minY
    path.move(to: CGPoint(x: rect.minX, y: baseY))
    path.addLine(to: CGPoint(x: rect.midX, y: tipY))
    path.addLine(to: CGPoint(x: rect.maxX, y: baseY))
    return path
  }
}
