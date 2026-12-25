import SwiftUI

enum EditorBarYield: CaseIterable {
  case hint
  case findField
  case actionDetail
  case chipWide
  case itemWide
  case chip
}

struct EditorBarPart: Equatable {
  enum Side {
    case leading
    case trailing
  }

  var side = Side.leading
  var drops: EditorBarYield?
  var grows: EditorBarYield?
}

struct EditorBarSlot: Equatable {
  var offered: CGFloat
  var width: CGFloat
}

struct EditorBarLayout: Layout {
  let spacing: CGFloat

  static let space = "editorBarRow"

  struct Cache {
    var parts: [EditorBarPart]
    var minimums: [CGFloat]
    var last: (available: CGFloat, slots: [EditorBarSlot?])?
  }

  func makeCache(subviews: Subviews) -> Cache {
    Cache(
      parts: subviews.map { $0[EditorBarPartKey.self] },
      minimums: subviews.map { $0.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width },
      last: nil)
  }

  func updateCache(_ cache: inout Cache, subviews: Subviews) {
    cache = makeCache(subviews: subviews)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    let slots = self.slots(
      available: proposal.width ?? .infinity, subviews: subviews, cache: &cache)
    let height =
      proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
    return CGSize(width: proposal.width ?? total(slots), height: height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
  ) {
    let slots = self.slots(available: bounds.width, subviews: subviews, cache: &cache)
    func place(_ index: Int, at x: CGFloat, _ slot: EditorBarSlot) {
      subviews[index].place(
        at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: slot.offered, height: bounds.height))
    }
    let kept = slots.indices.filter { slots[$0] != nil }
    let leading = kept.filter { cache.parts[$0].side == .leading }
    let trailing = kept.filter { cache.parts[$0].side == .trailing }
    var x = bounds.minX
    for index in leading {
      place(index, at: x, slots[index]!)
      x += slots[index]!.width + spacing
    }
    if total(slots) > bounds.width {
      for index in trailing {
        x += spacing
        place(index, at: x, slots[index]!)
        x += slots[index]!.width
      }
    } else {
      x = bounds.maxX
      for index in trailing.reversed() {
        x -= slots[index]!.width
        place(index, at: x, slots[index]!)
        x -= spacing
      }
    }
    for index in slots.indices where slots[index] == nil {
      subviews[index].place(
        at: CGPoint(x: bounds.maxX + spacing, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: cache.minimums[index], height: bounds.height))
    }
  }

  private func total(_ slots: [EditorBarSlot?]) -> CGFloat {
    let kept = slots.compactMap { $0 }
    return kept.reduce(0) { $0 + $1.width } + spacing * CGFloat(kept.count)
  }

  private func slots(available: CGFloat, subviews: Subviews, cache: inout Cache)
    -> [EditorBarSlot?]
  {
    if let last = cache.last, last.available == available { return last.slots }
    let slots = Self.slots(
      parts: cache.parts, minimums: cache.minimums, available: available, spacing: spacing
    ) { index, width in
      subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).width
    }
    cache.last = (available, slots)
    return slots
  }

  static func slots(
    parts: [EditorBarPart], minimums: [CGFloat], available: CGFloat, spacing: CGFloat,
    measure: (Int, CGFloat) -> CGFloat
  ) -> [EditorBarSlot?] {
    var slots: [EditorBarSlot?] = parts.indices.map { index in
      parts[index].drops == nil
        ? EditorBarSlot(offered: minimums[index], width: minimums[index]) : nil
    }
    var rest = slots.compactMap { $0 }.reduce(available) { $0 - $1.width - spacing }
    for yield in EditorBarYield.allCases.reversed() {
      for index in parts.indices where parts[index].drops == yield {
        guard minimums[index] + spacing <= rest else { continue }
        slots[index] = EditorBarSlot(offered: minimums[index], width: minimums[index])
        rest -= minimums[index] + spacing
      }
      for index in parts.indices where parts[index].grows == yield {
        guard let slot = slots[index], rest > 0 else { continue }
        let offered = slot.width + rest
        let width = min(max(measure(index, offered), slot.width), offered)
        slots[index] = EditorBarSlot(offered: offered, width: width)
        rest -= width - slot.width
      }
    }
    return slots
  }
}

private struct EditorBarPartKey: LayoutValueKey {
  static let defaultValue = EditorBarPart()
}

extension View {
  func editorBarPart(
    _ side: EditorBarPart.Side = .leading, drops: EditorBarYield? = nil,
    grows: EditorBarYield? = nil
  ) -> some View {
    modifier(EditorBarDroppable(isDroppable: drops != nil))
      .layoutValue(
        key: EditorBarPartKey.self, value: EditorBarPart(side: side, drops: drops, grows: grows))
  }

  func onBarChipFrameChange(_ report: @escaping (CGRect?) -> Void) -> some View {
    onGeometryChange(for: CGRect?.self) { proxy in
      proxy.isInEditorBarRow ? proxy.frame(in: .named(EditorBarRoot.space)) : nil
    } action: {
      report($0)
    }
    .onDisappear { report(nil) }
  }
}

private extension GeometryProxy {
  var isInEditorBarRow: Bool {
    guard let row = bounds(of: .named(EditorBarLayout.space)) else { return true }
    return row.intersects(CGRect(origin: .zero, size: size))
  }
}

private struct EditorBarDroppable: ViewModifier {
  let isDroppable: Bool
  @State private var isPlaced = true

  func body(content: Content) -> some View {
    if isDroppable {
      content
        .allowsHitTesting(isPlaced)
        .onGeometryChange(for: Bool.self) {
          $0.isInEditorBarRow
        } action: {
          isPlaced = $0
        }
    } else {
      content
    }
  }
}
