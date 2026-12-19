import AppKit
import Foundation

/// 省略候補の組み立て単位（元 URL の単位と合成省略記号を型で区別し `"……"` を構造的に防ぐ）。
enum LinkHoverPiece {
  case unit(LinkHoverFormatter.Unit)
  case ellipsis
}

/// 連続する `.ellipsis` を自動的に 1 つへ畳む安全なビルダ。
struct LinkHoverPieceBuilder {
  private(set) var pieces: [LinkHoverPiece] = []

  mutating func append(_ unit: LinkHoverFormatter.Unit) {
    pieces.append(.unit(unit))
  }

  mutating func append(_ units: some Sequence<LinkHoverFormatter.Unit>) {
    for unit in units { pieces.append(.unit(unit)) }
  }

  mutating func append(_ items: some Sequence<LinkHoverPiece>) {
    for item in items {
      switch item {
      case .unit(let unit): pieces.append(.unit(unit))
      case .ellipsis: appendEllipsis()
      }
    }
  }

  mutating func appendEllipsis() {
    if case .ellipsis = pieces.last { return }
    pieces.append(.ellipsis)
  }

  func materialize(ellipsis: LinkHoverFormatter.Unit) -> [LinkHoverFormatter.Unit] {
    pieces.map { piece in
      switch piece {
      case .unit(let unit): unit
      case .ellipsis: ellipsis
      }
    }
  }
}

/// `LinkHoverFormatter` の構造保護中央省略と実描画幅収束。
extension LinkHoverFormatter {
  /// 許容テキスト幅に収まるよう、構造（実ホスト名・ファイル名・`\u{XXXX}`）を保護しつつ中央省略する。
  /// 実描画幅（`CTLine`）で省略要否と最終収まりを検証し、和欧間スペース等による幅超過を防ぐ。
  static func fitted(_ parsed: Parsed, maxTextWidth: CGFloat) -> LinkHoverDisplay {
    guard parsed.fullTextWidth > maxTextWidth else { return parsed.display }
    guard maxTextWidth > 0 else {
      return LinkHoverDisplay(runs: [], hasUnsafe: parsed.hasUnsafe)
    }

    let ellipsis = Unit(text: "…", tone: .secondary, width: measureUnit("…", tone: .secondary))
    let runs = converge(maxTextWidth: maxTextWidth) { budget in
      buildCandidate(parsed: parsed, budget: budget, ellipsis: ellipsis)
    }
    return LinkHoverDisplay(runs: runs, hasUnsafe: parsed.hasUnsafe)
  }

  private static func converge(
    maxTextWidth: CGFloat, build: (CGFloat) -> [Unit]
  ) -> [LinkHoverDisplay.Run] {
    var budget = maxTextWidth
    var bestRuns: [LinkHoverDisplay.Run] = []
    for _ in 0..<10 {
      let candidate = build(budget)
      let runs = mergeRuns(candidate)
      bestRuns = runs
      let actual = measuredTextWidth(for: runs)
      if actual <= maxTextWidth { return runs }
      let excess = actual - maxTextWidth
      let approx = totalWidth(candidate)
      let nextBudget = min(budget - 1, approx - excess)
      if nextBudget <= 0 { break }
      budget = nextBudget
    }
    return bestRuns
  }

  private static func buildCandidate(
    parsed: Parsed, budget: CGFloat, ellipsis: Unit
  ) -> [Unit] {
    switch parsed.kind {
    case .web(let schemeEnd, let hostStart, let authorityEnd):
      return WebFitter(
        units: parsed.units,
        schemeEnd: schemeEnd, hostStart: hostStart, authorityEnd: authorityEnd,
        ellipsis: ellipsis
      ).fit(budget: budget, hasUnsafe: parsed.hasUnsafe)
    case .file(let hostEnd, let filenameStart, let filenameEnd):
      return FileFitter(
        units: parsed.units,
        hostEnd: hostEnd, filenameStart: filenameStart, filenameEnd: filenameEnd,
        ellipsis: ellipsis
      ).fit(budget: budget, hasUnsafe: parsed.hasUnsafe)
    case .other:
      return fitOther(
        units: parsed.units, hasUnsafe: parsed.hasUnsafe, budget: budget, ellipsis: ellipsis)
    }
  }

  // MARK: - 共通補助（`WebFitter`・`FileFitter` と共有）

  static func totalWidth(_ units: some Sequence<Unit>) -> CGFloat {
    units.reduce(CGFloat(0)) { $0 + $1.width }
  }

  static func pieceWidth(_ pieces: [LinkHoverPiece], ellipsis: Unit) -> CGFloat {
    pieces.reduce(CGFloat(0)) { acc, piece in
      switch piece {
      case .unit(let unit): acc + unit.width
      case .ellipsis: acc + ellipsis.width
      }
    }
  }

  static func takeCount(_ units: some Sequence<Unit>, maxCount: Int, budget: CGFloat) -> Int {
    var acc: CGFloat = 0
    var count = 0
    for unit in units {
      if count >= maxCount || acc + unit.width > budget { break }
      acc += unit.width
      count += 1
    }
    return count
  }

  /// 後続区間（パスやクエリ／フラグメント）を許容幅内で収める。非空で収まらない場合は省略記号を付ける。
  static func fitTrailingRest(
    _ units: [Unit], budget: CGFloat, keepLeading: Bool, ellipsis: Unit
  ) -> [LinkHoverPiece] {
    guard !units.isEmpty, budget > 0 else { return [] }
    if totalWidth(units) <= budget { return units.map(LinkHoverPiece.unit) }
    guard budget >= ellipsis.width else { return [] }
    if keepLeading, let first = units.first, units.count > 1,
      budget >= first.width + ellipsis.width + 24
    {
      let rem = budget - first.width - ellipsis.width
      let tailCount = takeCount(units.reversed(), maxCount: units.count - 1, budget: rem)
      var b = LinkHoverPieceBuilder()
      b.append(first)
      b.appendEllipsis()
      b.append(units[(units.count - tailCount)..<units.count])
      return b.pieces
    }
    let tailCount = takeCount(
      units.reversed(), maxCount: units.count, budget: budget - ellipsis.width)
    var b = LinkHoverPieceBuilder()
    b.appendEllipsis()
    b.append(units[(units.count - tailCount)..<units.count])
    return b.pieces
  }

  private static func fitOther(
    units: [Unit], hasUnsafe: Bool, budget: CGFloat, ellipsis: Unit
  ) -> [Unit] {
    let inner = max(0, budget - ellipsis.width)
    let headBudget = inner * 0.55
    let tailBudget = max(0, inner - headBudget)
    let headCount = takeCount(units, maxCount: units.count, budget: headBudget)
    let tailCount = takeCount(
      units.reversed(), maxCount: units.count - headCount, budget: tailBudget)
    if headCount + tailCount >= units.count { return units }

    let keptHead = units[0..<headCount]
    let keptTail = units[(units.count - tailCount)..<units.count]
    if hasUnsafe,
      !keptHead.contains(where: { $0.tone == .unsafe }),
      !keptTail.contains(where: { $0.tone == .unsafe }),
      let unsafeIndex = (headCount..<(units.count - tailCount)).first(where: {
        units[$0].tone == .unsafe
      })
    {
      return fitOtherWithUnsafe(
        units: units, unsafeIndex: unsafeIndex, budget: budget, ellipsis: ellipsis)
    }

    var b = LinkHoverPieceBuilder()
    b.append(keptHead)
    b.appendEllipsis()
    b.append(keptTail)
    return b.materialize(ellipsis: ellipsis)
  }

  private static func fitOtherWithUnsafe(
    units: [Unit], unsafeIndex: Int, budget: CGFloat, ellipsis: Unit
  ) -> [Unit] {
    let u = units[unsafeIndex]
    let leftAll = units[0..<unsafeIndex]
    let rightAll = units[(unsafeIndex + 1)..<units.count]
    let leftEllipsis = leftAll.isEmpty ? 0 : ellipsis.width
    let rightEllipsis = rightAll.isEmpty ? 0 : ellipsis.width
    let rem = max(0, budget - u.width - leftEllipsis - rightEllipsis)
    let leftCount = takeCount(leftAll, maxCount: leftAll.count, budget: rem * 0.55)
    let rightCount = takeCount(rightAll.reversed(), maxCount: rightAll.count, budget: rem * 0.45)

    var b = LinkHoverPieceBuilder()
    b.append(leftAll.prefix(leftCount))
    if leftCount < leftAll.count { b.appendEllipsis() }
    b.append(u)
    if rightCount < rightAll.count { b.appendEllipsis() }
    b.append(rightAll.suffix(rightCount))
    return b.materialize(ellipsis: ellipsis)
  }
}
