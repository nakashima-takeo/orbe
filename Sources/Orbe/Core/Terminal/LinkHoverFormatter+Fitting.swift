import AppKit
import Foundation

private struct FitUnit {
  let text: String
  let tone: LinkHoverDisplay.Tone
  let width: CGFloat
}

private struct WebBounds {
  let schemeEnd: Int
  let hostStart: Int
  let authorityEnd: Int
}

/// `LinkHoverFormatter` の幅計測と構造保護中央省略。
extension LinkHoverFormatter {
  /// チップ全体の推定幅（文字幅＋左右パディング・枠・余裕）。
  static func estimatedChipWidth(for display: LinkHoverDisplay) -> CGFloat {
    let textWidth = totalWidth(expandUnits(display))
    return ceil(textWidth + LinkHoverPlacement.horizontalChrome)
  }

  /// 許容テキスト幅に収まるよう、構造（実ホスト名・ファイル名・`\u{XXXX}`）を保護しつつ中央省略する。
  static func fitted(_ display: LinkHoverDisplay, maxTextWidth: CGFloat) -> LinkHoverDisplay {
    let units = expandUnits(display)
    guard totalWidth(units) > maxTextWidth else { return display }
    guard maxTextWidth > 0 else {
      return LinkHoverDisplay(runs: [], kind: display.kind, hasUnsafe: display.hasUnsafe)
    }

    let ellipsis = FitUnit(text: "…", tone: .secondary, width: measure("…", tone: .secondary))
    let budget = max(0, maxTextWidth - ellipsis.width)
    let (headBudget, tailBudget) = splitBudget(budget, kind: display.kind, units: units)

    let headCount = takeCount(units, maxCount: units.count, budget: headBudget)
    let tailCount = takeCount(
      units.reversed(), maxCount: units.count - headCount, budget: tailBudget)
    if headCount + tailCount >= units.count { return display }

    if case .web(let schemeEnd, let hostStart, let authorityEnd) = display.kind,
      hostStart > schemeEnd + 1,
      headCount < authorityEnd
    {
      let built = UserinfoFit(
        units: units,
        bounds: WebBounds(schemeEnd: schemeEnd, hostStart: hostStart, authorityEnd: authorityEnd),
        maxTextWidth: maxTextWidth, ellipsis: ellipsis
      ).fit(hasUnsafe: display.hasUnsafe)
      return LinkHoverDisplay(
        runs: mergeRuns(built), kind: display.kind, hasUnsafe: display.hasUnsafe)
    }

    let omittedRange = headCount..<(units.count - tailCount)
    let keptHead = units[0..<headCount]
    let keptTail = units[(units.count - tailCount)..<units.count]
    if display.hasUnsafe,
      !keptHead.contains(where: { $0.tone == .unsafe }),
      !keptTail.contains(where: { $0.tone == .unsafe }),
      let unsafeIndex = omittedRange.first(where: { units[$0].tone == .unsafe })
    {
      let built = fitWithMiddleUnsafe(
        units: units, unsafeIndex: unsafeIndex, kind: display.kind,
        maxTextWidth: maxTextWidth, ellipsis: ellipsis)
      return LinkHoverDisplay(
        runs: mergeRuns(built), kind: display.kind, hasUnsafe: display.hasUnsafe)
    }

    var built: [FitUnit] = []
    built.reserveCapacity(headCount + tailCount + 1)
    built.append(contentsOf: keptHead)
    built.append(ellipsis)
    built.append(contentsOf: keptTail)
    return LinkHoverDisplay(
      runs: mergeRuns(built), kind: display.kind, hasUnsafe: display.hasUnsafe)
  }

  // MARK: - 計測・予算配分

  private static func expandUnits(_ display: LinkHoverDisplay) -> [FitUnit] {
    var units: [FitUnit] = []
    for run in display.runs {
      if run.tone == .unsafe {
        units.append(
          FitUnit(text: run.text, tone: .unsafe, width: measure(run.text, tone: .unsafe)))
      } else {
        for ch in run.text {
          let s = String(ch)
          units.append(FitUnit(text: s, tone: run.tone, width: measure(s, tone: run.tone)))
        }
      }
    }
    return units
  }

  private static func measure(_ text: String, tone: LinkHoverDisplay.Tone) -> CGFloat {
    let font = tone == .unsafe ? Theme.Typography.caption : Theme.Typography.codeSmall
    return (text as NSString).size(withAttributes: [.font: font]).width
  }

  fileprivate static func totalWidth(_ units: some Sequence<FitUnit>) -> CGFloat {
    units.reduce(CGFloat(0)) { $0 + $1.width }
  }

  private static func splitBudget(
    _ budget: CGFloat, kind: LinkHoverDisplay.Kind, units: [FitUnit], minSideCap: CGFloat = 96
  ) -> (head: CGFloat, tail: CGFloat) {
    switch kind {
    case .web(_, _, let authorityEndUnit):
      let end = min(authorityEndUnit, units.count)
      return prioritizeLeading(
        totalWidth(units[0..<end]), budget: budget, minTrailingCap: minSideCap)
    case .file(let filenameStartUnit):
      let start = min(filenameStartUnit, units.count)
      return prioritizeTrailing(
        totalWidth(units[start..<units.count]), budget: budget, minLeadingCap: minSideCap)
    case .other:
      let headBudget = budget * 0.55
      return (headBudget, max(0, budget - headBudget))
    }
  }

  private static func prioritizeLeading(
    _ leadingWidth: CGFloat, budget: CGFloat, minTrailingCap: CGFloat
  ) -> (head: CGFloat, tail: CGFloat) {
    let minTrailing = min(budget * 0.30, minTrailingCap)
    let head = min(max(leadingWidth, budget * 0.55), max(0, budget - minTrailing))
    return (head, max(0, budget - head))
  }

  private static func prioritizeTrailing(
    _ trailingWidth: CGFloat, budget: CGFloat, minLeadingCap: CGFloat
  ) -> (head: CGFloat, tail: CGFloat) {
    let minLeading = min(budget * 0.30, minLeadingCap)
    let tail = min(max(trailingWidth, budget * 0.55), max(0, budget - minLeading))
    return (max(0, budget - tail), tail)
  }

  // MARK: - 中盤危険文字保護・共通補助

  fileprivate static func fitWithMiddleUnsafe(
    units: [FitUnit], unsafeIndex: Int, kind: LinkHoverDisplay.Kind,
    maxTextWidth: CGFloat, ellipsis: FitUnit
  ) -> [FitUnit] {
    let unsafeUnit = units[unsafeIndex]
    let leftAll = Array(units[0..<unsafeIndex])
    let rightAll = Array(units[(unsafeIndex + 1)..<units.count])
    let remaining = max(0, maxTextWidth - unsafeUnit.width - ellipsis.width * 2)

    let (leftBudget, rightBudget): (CGFloat, CGFloat)
    switch kind {
    case .web(_, _, let authorityEndUnit):
      let end = min(authorityEndUnit, leftAll.count)
      (leftBudget, rightBudget) = prioritizeLeading(
        totalWidth(leftAll[0..<end]), budget: remaining, minTrailingCap: 72)
    case .file(let filenameStartUnit):
      let start = max(0, filenameStartUnit - (unsafeIndex + 1))
      let width = start < rightAll.count ? totalWidth(rightAll[start..<rightAll.count]) : 0
      (leftBudget, rightBudget) = prioritizeTrailing(width, budget: remaining, minLeadingCap: 72)
    case .other:
      (leftBudget, rightBudget) = (remaining * 0.55, remaining * 0.45)
    }

    let leftCount = takeCount(leftAll, maxCount: leftAll.count, budget: leftBudget)
    if case .web(let schemeEnd, let hostStart, let authorityEnd) = kind,
      hostStart > schemeEnd + 1,
      leftCount < authorityEnd
    {
      return UserinfoFit(
        units: units,
        bounds: WebBounds(schemeEnd: schemeEnd, hostStart: hostStart, authorityEnd: authorityEnd),
        maxTextWidth: maxTextWidth, ellipsis: ellipsis
      ).fit(hasUnsafe: true)
    }
    let rightCount = takeCount(rightAll.reversed(), maxCount: rightAll.count, budget: rightBudget)

    var out: [FitUnit] = []
    out.append(contentsOf: leftAll[0..<leftCount])
    if leftCount < leftAll.count { out.append(ellipsis) }
    out.append(unsafeUnit)
    if rightCount < rightAll.count { out.append(ellipsis) }
    out.append(contentsOf: rightAll[(rightAll.count - rightCount)..<rightAll.count])
    return out
  }

  fileprivate static func takeCount(
    _ units: some Sequence<FitUnit>, maxCount: Int, budget: CGFloat
  ) -> Int {
    var acc: CGFloat = 0
    var count = 0
    for unit in units {
      if count >= maxCount || acc + unit.width > budget { break }
      acc += unit.width
      count += 1
    }
    return count
  }

  private static func mergeRuns(_ units: [FitUnit]) -> [LinkHoverDisplay.Run] {
    var runs: [LinkHoverDisplay.Run] = []
    for unit in units {
      if unit.tone != .unsafe, let last = runs.last, last.tone == unit.tone {
        runs[runs.count - 1] = .init(text: last.text + unit.text, tone: last.tone)
      } else {
        runs.append(.init(text: unit.text, tone: unit.tone))
      }
    }
    return runs
  }
}

/// 長い `userinfo@` により実ホストが押し出される Web URL で、`userinfo` 側を優先省略して `@hostPort` を保護する。
private struct UserinfoFit {
  let scheme: [FitUnit]
  let userinfoBody: [FitUnit]
  let atHost: [FitUnit]
  let rest: [FitUnit]
  let maxTextWidth: CGFloat
  let ellipsis: FitUnit

  init(
    units: [FitUnit], bounds: WebBounds, maxTextWidth: CGFloat, ellipsis: FitUnit
  ) {
    let atIndex = bounds.hostStart - 1
    scheme = Array(units[0..<bounds.schemeEnd])
    userinfoBody = Array(units[bounds.schemeEnd..<atIndex])
    atHost = Array(units[atIndex..<bounds.authorityEnd])
    rest = Array(units[bounds.authorityEnd..<units.count])
    self.maxTextWidth = maxTextWidth
    self.ellipsis = ellipsis
  }

  func fit(hasUnsafe: Bool) -> [FitUnit] {
    let skeletonWidth =
      LinkHoverFormatter.totalWidth(scheme) + ellipsis.width + LinkHoverFormatter.totalWidth(atHost)
    let primary =
      skeletonWidth <= maxTextWidth
      ? fitWithScheme(skeletonWidth: skeletonWidth)
      : fitTightAtHost(maxWidth: maxTextWidth)
    guard hasUnsafe, !primary.contains(where: { $0.tone == .unsafe }) else { return primary }
    return injectUnsafe(fallback: primary)
  }

  private func fitWithScheme(skeletonWidth: CGFloat) -> [FitUnit] {
    let restPart = fitTrailingRest(rest, budget: maxTextWidth - skeletonWidth, keepLeading: true)
    return scheme + [ellipsis] + atHost + restPart
  }

  private func fitTightAtHost(maxWidth: CGFloat) -> [FitUnit] {
    if ellipsis.width + LinkHoverFormatter.totalWidth(atHost) <= maxWidth {
      return [ellipsis] + atHost
    }
    guard let atUnit = atHost.first else { return [] }
    let hostOnly = Array(atHost.dropFirst())
    let avail = max(0, maxWidth - ellipsis.width - atUnit.width)
    guard avail >= ellipsis.width else {
      let all = [ellipsis] + atHost
      let count = LinkHoverFormatter.takeCount(all, maxCount: all.count, budget: maxWidth)
      return Array(all.prefix(count))
    }
    let inner = avail - ellipsis.width
    let tailBudget = inner * 0.55
    let headCount = LinkHoverFormatter.takeCount(
      hostOnly, maxCount: hostOnly.count, budget: inner - tailBudget)
    let tailCount = LinkHoverFormatter.takeCount(
      hostOnly.reversed(), maxCount: hostOnly.count - headCount, budget: tailBudget)
    return [ellipsis, atUnit] + Array(hostOnly[0..<headCount]) + [ellipsis]
      + Array(hostOnly[(hostOnly.count - tailCount)..<hostOnly.count])
  }

  private func injectUnsafe(fallback: [FitUnit]) -> [FitUnit] {
    if let idx = userinfoBody.firstIndex(where: { $0.tone == .unsafe }) {
      return placeUnsafeBeforeHost(at: idx)
    }
    if let idx = atHost.firstIndex(where: { $0.tone == .unsafe }) {
      return LinkHoverFormatter.fitWithMiddleUnsafe(
        units: [ellipsis] + atHost, unsafeIndex: idx + 1, kind: .other,
        maxTextWidth: maxTextWidth, ellipsis: ellipsis)
    }
    if let idx = rest.firstIndex(where: { $0.tone == .unsafe }) {
      return placeUnsafeAfterHost(at: idx)
    }
    return fallback
  }

  private func placeUnsafeBeforeHost(at idx: Int) -> [FitUnit] {
    let u = userinfoBody[idx]
    var mid: [FitUnit] = idx > 0 ? [ellipsis, u] : [u]
    if idx + 1 < userinfoBody.count { mid.append(ellipsis) }
    let withScheme = scheme + mid + atHost
    if LinkHoverFormatter.totalWidth(withScheme) <= maxTextWidth {
      let rem = maxTextWidth - LinkHoverFormatter.totalWidth(withScheme)
      return withScheme + fitTrailingRest(rest, budget: rem, keepLeading: true)
    }
    var noScheme: [FitUnit] = [ellipsis, u]
    if idx + 1 < userinfoBody.count { noScheme.append(ellipsis) }
    noScheme.append(contentsOf: atHost)
    if LinkHoverFormatter.totalWidth(noScheme) <= maxTextWidth {
      let rem = maxTextWidth - LinkHoverFormatter.totalWidth(noScheme)
      return noScheme + fitTrailingRest(rest, budget: rem, keepLeading: true)
    }
    return fitHostWithUnsafe(u, beforeHost: true)
  }

  private func placeUnsafeAfterHost(at idx: Int) -> [FitUnit] {
    let u = rest[idx]
    let prefix: [FitUnit] = idx > 0 ? [ellipsis, u] : [u]
    let after = Array(rest[(idx + 1)...])
    let withScheme = scheme + [ellipsis] + atHost + prefix
    if LinkHoverFormatter.totalWidth(withScheme) <= maxTextWidth {
      let rem = maxTextWidth - LinkHoverFormatter.totalWidth(withScheme)
      return withScheme + fitTrailingRest(after, budget: rem, keepLeading: false)
    }
    let noScheme = [ellipsis] + atHost + prefix
    if LinkHoverFormatter.totalWidth(noScheme) <= maxTextWidth {
      let rem = maxTextWidth - LinkHoverFormatter.totalWidth(noScheme)
      return noScheme + fitTrailingRest(after, budget: rem, keepLeading: false)
    }
    return fitHostWithUnsafe(u, beforeHost: false)
  }

  private func fitHostWithUnsafe(_ unsafeUnit: FitUnit, beforeHost: Bool) -> [FitUnit] {
    let keptHostWidth = max(0, maxTextWidth - ellipsis.width - unsafeUnit.width)
    let keptHost = fitTightAtHost(maxWidth: keptHostWidth)
    return beforeHost ? [ellipsis, unsafeUnit] + keptHost : keptHost + [ellipsis, unsafeUnit]
  }

  private func fitTrailingRest(
    _ units: [FitUnit], budget: CGFloat, keepLeading: Bool
  ) -> [FitUnit] {
    guard !units.isEmpty, budget > 0 else { return [] }
    if LinkHoverFormatter.totalWidth(units) <= budget { return units }
    guard budget >= ellipsis.width else { return [] }
    if keepLeading, let first = units.first, units.count > 1,
      budget >= first.width + ellipsis.width + 24
    {
      let rem = budget - first.width - ellipsis.width
      let tailCount = LinkHoverFormatter.takeCount(
        units.reversed(), maxCount: units.count - 1, budget: rem)
      return [first, ellipsis] + Array(units[(units.count - tailCount)..<units.count])
    }
    let tailCount = LinkHoverFormatter.takeCount(
      units.reversed(), maxCount: units.count, budget: budget - ellipsis.width)
    return [ellipsis] + Array(units[(units.count - tailCount)..<units.count])
  }
}
