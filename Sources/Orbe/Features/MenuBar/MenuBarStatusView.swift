import SwiftUI

struct MenuBarStatusView: View {
  let store: AttentionStore
  let ui: MenuBarUIState
  let phase: MenuBarArrival.Phase
  var iconResolver = AgentIconResolver()

  static let transientMaxWidth: CGFloat = 330

  private static let transientWorkspaceCap: CGFloat = 120

  private static let transientJobStatusCap: CGFloat = 56
  private static let transientTriggerProblemCap: CGFloat = 90

  private static let transientOthersCap: CGFloat = 68

  private static let countCap: CGFloat = 22

  private static let pillPadding: CGFloat = 7

  private static let pillHeight: CGFloat = 22

  private static let pillShape = RoundedRectangle(cornerRadius: 5)

  private static let countGap: CGFloat = 5

  private static let glyphSize: CGFloat = 15

  private static let pillBudget = transientMaxWidth - pillPadding * 2

  private static let textBudget =
    pillBudget - glyphSize - Theme.Space.note - (countGap + countCap)

  private static let glossWidth: CGFloat = 80

  private static let glossBleed: CGFloat = 6

  private static let glossHeight = Self.pillHeight + Self.glossBleed * 2

  private static let glossSkew = CGAffineTransform(
    a: 1, b: 0, c: CGFloat(tan(-18 * Double.pi / 180)), d: 1, tx: 0, ty: 0)

  private static let glossOverhang = Self.glossHeight * abs(Self.glossSkew.c)

  private func eased(_ curve: UnitCurve) -> Double {
    phase.closing
      ? 1 - curve.value(at: 1 - phase.openness)
      : curve.value(at: phase.openness)
  }

  private var groundLift: Double { eased(MenuBarArrival.Curve.background) }
  private var textFold: Double { eased(MenuBarArrival.Curve.text) }
  private var countFold: Double { 1 - eased(MenuBarArrival.Curve.count) }

  private var slotCount: Int {
    guard let transient = store.transient, !phase.closing else { return store.count }
    return transient.arrivedCount
  }

  var body: some View {
    PillRow(spacing: Theme.Space.note, budget: Self.pillBudget) {
      brandGlyph.pillSlot(gap: 0, fold: 1)
      if let content = store.transient?.content {
        transientGroup(content).pillSlot(gap: Theme.Space.note, fold: textFold)
      }
      if slotCount > 0 {
        Text("\(slotCount)")
          .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
          .foregroundStyle(.primary)
          .pillSlot(gap: Self.countGap, fold: countFold, cap: Self.countCap)
      }
    }
    .padding(.horizontal, slotCount > 0 ? Self.pillPadding : Self.pillPadding * groundLift)
    .frame(height: Self.pillHeight)
    .background(pillGround)
    .overlay { if let gloss = phase.gloss { glossSweep(gloss) } }
    .onHover { ui.itemHovered = $0 }
    .padding(.horizontal, Theme.Space.hair)
  }

  private func transientGroup(_ content: AttentionStore.TransientContent) -> some View {
    PillRow(spacing: Theme.Space.note, budget: Self.textBudget) {
      switch content {
      case .tab(let row): tabSlots(row)
      case .job(let notice, let status, let others): jobSlots(notice, status, others)
      }
    }
  }

  @ViewBuilder private func tabSlots(_ row: AttentionRow) -> some View {
    if let kind = AgentStateIcon.kind(state: row.state) {
      StatusGlyphView(kind: kind, size: 11, symbol: iconResolver.symbol(for: kind))
        .environment(\.colorScheme, .dark)
    }
    textSlot(row.workspaceName, color: Color.theme.textPrimary)
      .pillSlotCap(Self.transientWorkspaceCap)
    HStack(spacing: Theme.Space.beat) {
      textSlot(row.message ?? row.title, color: Color.theme.textSecondary)
      if let mac = row.mac {
        MacBadge(name: mac, placement: .menuBar)
          .environment(\.colorScheme, .dark)
          .layoutPriority(1)
      }
    }
  }

  @ViewBuilder private func jobSlots(
    _ notice: JobNotice, _ status: String, _ others: String?
  ) -> some View {
    MarkGlyph(kind: .job, width: 12, color: notice.event.color)
      .environment(\.colorScheme, .dark)
    textSlot(notice.name, color: Color.theme.textPrimary)
    textSlot(status, color: Color.theme.textSecondary)
      .pillSlotCap(
        notice.isTriggerProblem ? Self.transientTriggerProblemCap : Self.transientJobStatusCap)
    if let others {
      textSlot(others, color: Color.theme.textSecondary).pillSlotCap(Self.transientOthersCap)
    }
  }

  private var brandGlyph: some View {
    let lift = eased(MenuBarArrival.Curve.glyph)
    return ZStack {
      OrbeMarkGlyph(size: Self.glyphSize, color: .primary)
        .opacity(slotCount > 0 ? 1 : 0.45 + 0.55 * lift)
      OrbeMarkGlyph(size: Self.glyphSize, color: Color.theme.textPrimary)
        .environment(\.colorScheme, .dark)
        .opacity(groundLift)
    }
  }

  private func textSlot(_ text: String, color: Color) -> some View {
    Text(text)
      .font(.system(size: 11, design: .monospaced))
      .foregroundStyle(color)
      .lineLimit(1)
      .truncationMode(.tail)
      .environment(\.colorScheme, .dark)
  }

  private var pillGround: some View {
    ZStack {
      Self.pillShape
        .fill(
          ui.dropdownOpen
            ? Color.theme.accentPrimary.opacity(0.35) : Color.theme.surfaceInk.opacity(0.16)
        )
        .opacity(slotCount > 0 ? 1 : 0)
      Self.pillShape
        .fill(Color.theme.bgBase)
        .overlay(Self.pillShape.fill(Color.theme.accentPrimary.opacity(0.35)))
        .overlay(
          Self.pillShape
            .strokeBorder(Color.theme.accentPrimary.opacity(0.6), lineWidth: Theme.Stroke.hairline)
        )
        .environment(\.colorScheme, .dark)
        .opacity(groundLift)
    }
  }

  private func glossSweep(_ progress: Double) -> some View {
    GeometryReader { geo in
      LinearGradient(
        colors: [
          Color.theme.surfaceInk.opacity(0), Color.theme.surfaceInk.opacity(0.5),
          Color.theme.surfaceInk.opacity(0),
        ],
        startPoint: .leading, endPoint: .trailing
      )
      .frame(width: Self.glossWidth, height: Self.glossHeight)
      .transformEffect(Self.glossSkew)
      .offset(
        x: -Self.glossWidth
          + (geo.size.width + Self.glossWidth + Self.glossOverhang)
            * MenuBarArrival.Curve.gloss.value(at: progress),
        y: -Self.glossBleed)
    }
    .clipShape(Self.pillShape)
    .environment(\.colorScheme, .dark)
    .allowsHitTesting(false)
  }
}

extension JobNotice.Event {
  var color: Color {
    switch self {
    case .waitingInput: Color.theme.stateWaiting
    case .failed, .triggerProblem: Color.theme.danger
    case .succeeded: Color.theme.stateDone
    }
  }
}

private struct PillSlotCap: LayoutValueKey {
  static let defaultValue: CGFloat = .infinity
}

private struct PillSlotGap: LayoutValueKey {
  static let defaultValue: CGFloat? = nil
}

private struct PillSlotFold: LayoutValueKey {
  static let defaultValue: Double = 1
}

extension View {
  func pillSlot(gap: CGFloat, fold: Double, cap: CGFloat = .infinity) -> some View {
    mask { GeometryReader { geo in Color.black.frame(width: geo.size.width * fold) } }
      .opacity(fold)
      .layoutValue(key: PillSlotGap.self, value: gap)
      .layoutValue(key: PillSlotFold.self, value: fold)
      .layoutValue(key: PillSlotCap.self, value: cap)
  }

  func pillSlotCap(_ cap: CGFloat) -> some View {
    layoutValue(key: PillSlotCap.self, value: cap)
  }
}

struct PillRow: Layout {
  let spacing: CGFloat
  let budget: CGFloat

  struct Cache {
    var widths: [CGFloat]
    var gaps: [CGFloat]
    var height: CGFloat
  }

  func makeCache(subviews: Subviews) -> Cache { measure(subviews) }
  func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = measure(subviews) }

  private func measure(_ subviews: Subviews) -> Cache {
    let gaps = subviews.enumerated().map { index, subview in
      index == 0 ? 0 : (subview[PillSlotGap.self] ?? spacing)
    }
    let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
    let claims = subviews.enumerated().map { index, subview -> CGFloat in
      let cap = subview[PillSlotCap.self]
      return cap.isFinite ? gaps[index] + cap : 0
    }
    var reserved = claims.reduce(0, +)

    var remaining = budget
    var widths: [CGFloat] = []
    var height: CGFloat = 0
    for (index, subview) in subviews.enumerated() {
      reserved -= claims[index]
      remaining -= gaps[index]
      let ideal = ideals[index]
      let allowance = min(subview[PillSlotCap.self], max(0, remaining - reserved))
      let width =
        ideal.width <= allowance
        ? ideal.width
        : subview.sizeThatFits(ProposedViewSize(width: allowance, height: nil)).width
      widths.append(width)
      remaining -= width
      height = max(height, ideal.height)
    }
    return Cache(widths: widths, gaps: gaps, height: height)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    var width: CGFloat = 0
    for (index, subview) in subviews.enumerated() {
      width += (cache.gaps[index] + cache.widths[index]) * CGFloat(subview[PillSlotFold.self])
    }
    return CGSize(width: width, height: cache.height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
  ) {
    var x = bounds.minX
    for (index, subview) in subviews.enumerated() {
      let fold = CGFloat(subview[PillSlotFold.self])
      let width = cache.widths[index]
      x += cache.gaps[index] * fold
      subview.place(
        at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width * fold
    }
  }
}
