import SwiftUI

/// 幅が 0 より大きい子どうしの間だけ `spacing` を置く 1 行レイアウト。
/// 全子の最小幅を先に確保してから `layoutPriority` の高い子へ順に残り幅を配り、
/// `TruncatingSlot` や中央案内が幅 0 に畳まれた位置に二重余白を残さない。
/// 配分後に余白が残る場合は、最初の `layoutPriority > 0` の非空子の直前へ入れて右端群を右寄せする。
struct WorktreePaletteFooterLayout: Layout {
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard !subviews.isEmpty else { return .zero }
    let widths = resolveWidths(subviews: subviews, proposal: proposal)
    let total = totalWidth(widths)
    let height =
      zip(subviews, widths).map { subview, width in
        subview.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
      }.max() ?? 0
    if let proposed = proposal.width, proposed.isFinite {
      return CGSize(width: max(proposed, total), height: proposal.height ?? height)
    }
    return CGSize(width: total, height: proposal.height ?? height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard !subviews.isEmpty else { return }
    let widths = resolveWidths(
      subviews: subviews, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    let slack = max(0, bounds.width - totalWidth(widths))
    let firstTrailing = subviews.indices.first { widths[$0] > 0 && subviews[$0].priority > 0 }
    var x = bounds.minX
    var placedAny = false
    for (index, subview) in subviews.enumerated() {
      let width = widths[index]
      guard width > 0 else {
        subview.place(
          at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
          proposal: ProposedViewSize(width: 0, height: bounds.height))
        continue
      }
      if placedAny { x += spacing }
      if index == firstTrailing { x += slack }
      subview.place(
        at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width
      placedAny = true
    }
  }

  private func resolveWidths(subviews: Subviews, proposal: ProposedViewSize) -> [CGFloat] {
    guard let available = proposal.width, available.isFinite else {
      return subviews.map {
        $0.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width
      }
    }
    var widths = subviews.map {
      $0.sizeThatFits(ProposedViewSize(width: 0, height: proposal.height)).width
    }
    var nonEmpty = widths.count { $0 > 0 }
    var remaining = available - totalWidth(widths)
    let order = subviews.indices.sorted {
      if subviews[$0].priority != subviews[$1].priority {
        return subviews[$0].priority > subviews[$1].priority
      }
      return $0 < $1
    }
    for index in order {
      guard remaining > 0 else { break }
      let extraGap = (widths[index] == 0 && nonEmpty > 0) ? spacing : 0
      let budget = remaining - extraGap
      guard budget > 0 else { continue }
      let target = widths[index] + budget
      let measured = subviews[index].sizeThatFits(
        ProposedViewSize(width: target, height: proposal.height)
      ).width
      if widths[index] == 0 {
        guard measured > 0, measured <= budget + 1e-6 else { continue }
        let adopted = min(measured, budget)
        widths[index] = adopted
        remaining -= adopted + extraGap
        nonEmpty += 1
      } else if measured > widths[index] {
        let clamped = min(measured, target)
        remaining -= clamped - widths[index]
        widths[index] = clamped
      }
    }
    return widths
  }

  private func totalWidth(_ widths: [CGFloat]) -> CGFloat {
    let nonEmpty = widths.count { $0 > 0 }
    return widths.reduce(0, +) + spacing * CGFloat(max(0, nonEmpty - 1))
  }
}
