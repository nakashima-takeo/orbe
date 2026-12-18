import AppKit
import Foundation

/// 端末リンクのホバー表示モデル（2 トーン分解・不可視文字可視化・省略後の最終ラン列）。
struct LinkHoverDisplay: Equatable {
  enum Tone: Equatable { case primary, secondary, muted, unsafe }

  struct Run: Equatable {
    let text: String
    let tone: Tone
  }

  enum Kind: Equatable {
    case web(authorityEndUnit: Int)
    case file(filenameStartUnit: Int)
    case other
  }

  let runs: [Run]
  let kind: Kind
  let hasUnsafe: Bool
}

/// ホバー表示用の URL 2 トーン分解・不可視文字トークン化・構造保護の中央省略（純ロジック）。
enum LinkHoverFormatter {
  private struct Unit {
    let text: String
    let tone: LinkHoverDisplay.Tone
    let width: CGFloat
  }

  private struct RunBuilder {
    private(set) var runs: [LinkHoverDisplay.Run] = []
    private(set) var unitCount = 0
    private(set) var hasUnsafe = false

    mutating func append(_ text: Substring, tone: LinkHoverDisplay.Tone) {
      guard !text.isEmpty else { return }
      var normalScalars = String.UnicodeScalarView()
      func flushNormal() {
        guard !normalScalars.isEmpty else { return }
        let chunk = String(normalScalars)
        runs.append(.init(text: chunk, tone: tone))
        unitCount += chunk.count
        normalScalars = String.UnicodeScalarView()
      }
      for scalar in text.unicodeScalars {
        if UntrustedLink.isUnsafeCharacter(scalar) {
          flushNormal()
          runs.append(.init(text: UntrustedLink.escapeUnsafe(scalar), tone: .unsafe))
          unitCount += 1
          hasUnsafe = true
        } else {
          normalScalars.append(scalar)
        }
      }
      flushNormal()
    }
  }

  /// 生 URL を 2 トーン＋不可視文字トークン列へ分解する。
  static func parse(_ raw: String) -> LinkHoverDisplay {
    if let web = parseWeb(raw) { return web }
    if let file = parseFile(raw) { return file }
    return parseOther(raw)
  }

  /// チップ全体の推定幅（文字幅＋左右パディング・枠・余裕）。
  static func estimatedChipWidth(for display: LinkHoverDisplay) -> CGFloat {
    let textWidth = expandUnits(display).reduce(CGFloat(0)) { $0 + $1.width }
    return ceil(textWidth + LinkHoverPlacement.horizontalChrome)
  }

  /// 許容テキスト幅に収まるよう、構造（実ホスト名・ファイル名・`\u{XXXX}`）を保護しつつ中央省略する。
  static func fitted(_ display: LinkHoverDisplay, maxTextWidth: CGFloat) -> LinkHoverDisplay {
    let units = expandUnits(display)
    let totalWidth = units.reduce(CGFloat(0)) { $0 + $1.width }
    guard totalWidth > maxTextWidth else { return display }
    guard maxTextWidth > 0 else {
      return LinkHoverDisplay(runs: [], kind: display.kind, hasUnsafe: display.hasUnsafe)
    }

    let ellipsis = Unit(text: "…", tone: .secondary, width: measure("…", tone: .secondary))
    let budget = max(0, maxTextWidth - ellipsis.width)
    let (headBudget, tailBudget) = splitBudget(budget, kind: display.kind, units: units)

    let headCount = takeCount(units, maxCount: units.count, budget: headBudget)
    let tailCount = takeCount(
      units.reversed(), maxCount: units.count - headCount, budget: tailBudget)
    if headCount + tailCount >= units.count { return display }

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

    var built: [Unit] = []
    built.reserveCapacity(headCount + tailCount + 1)
    built.append(contentsOf: keptHead)
    built.append(ellipsis)
    built.append(contentsOf: keptTail)
    return LinkHoverDisplay(
      runs: mergeRuns(built), kind: display.kind, hasUnsafe: display.hasUnsafe)
  }

  // MARK: - URL 種別分解

  private static func parseWeb(_ raw: String) -> LinkHoverDisplay? {
    let schemeLength: Int
    if hasASCIIPrefix(raw, "https://") {
      schemeLength = 8
    } else if hasASCIIPrefix(raw, "http://") {
      schemeLength = 7
    } else {
      return nil
    }
    let schemeEnd = raw.index(raw.startIndex, offsetBy: schemeLength)
    let afterScheme = raw[schemeEnd...]
    let authorityEnd =
      afterScheme.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? raw.endIndex
    let authority = raw[schemeEnd..<authorityEnd]
    let rest = raw[authorityEnd...]

    let userinfo: Substring
    let hostPort: Substring
    if let at = authority.lastIndex(of: "@") {
      let afterAt = authority.index(after: at)
      userinfo = authority[..<afterAt]
      hostPort = authority[afterAt...]
    } else {
      userinfo = raw[schemeEnd..<schemeEnd]
      hostPort = authority
    }
    guard !hostPort.isEmpty else { return parseOther(raw) }

    var builder = RunBuilder()
    builder.append(raw[..<schemeEnd], tone: .muted)
    builder.append(userinfo, tone: .secondary)
    builder.append(hostPort, tone: .primary)
    let authorityEndUnit = builder.unitCount
    builder.append(rest, tone: .secondary)
    return LinkHoverDisplay(
      runs: builder.runs, kind: .web(authorityEndUnit: authorityEndUnit),
      hasUnsafe: builder.hasUnsafe)
  }

  private static func parseFile(_ raw: String) -> LinkHoverDisplay? {
    guard hasASCIIPrefix(raw, "file://") else { return nil }
    let schemeEnd = raw.index(raw.startIndex, offsetBy: 7)
    let afterScheme = raw[schemeEnd...]
    let suffixStart = afterScheme.firstIndex { $0 == "?" || $0 == "#" } ?? raw.endIndex
    let body = raw[schemeEnd..<suffixStart]
    let suffix = raw[suffixStart...]

    guard let firstSlash = body.firstIndex(of: "/") else { return parseOther(raw) }
    let afterFirstSlash = body.index(after: firstSlash)
    let pathAfterRoot = body[afterFirstSlash...]

    var builder = RunBuilder()
    if pathAfterRoot.isEmpty {
      builder.append(raw[..<schemeEnd], tone: .muted)
      builder.append(body, tone: .primary)
      builder.append(suffix, tone: .muted)
      return LinkHoverDisplay(runs: builder.runs, kind: .other, hasUnsafe: builder.hasUnsafe)
    }

    if body.first == "/" {
      builder.append(raw[..<afterFirstSlash], tone: .muted)
    } else {
      builder.append(raw[..<schemeEnd], tone: .muted)
      builder.append(body[..<afterFirstSlash], tone: .secondary)
    }

    let (dirPart, namePart) = splitFilePath(pathAfterRoot)
    builder.append(dirPart, tone: .secondary)
    let filenameStartUnit = builder.unitCount
    builder.append(namePart, tone: .primary)
    builder.append(suffix, tone: .muted)
    return LinkHoverDisplay(
      runs: builder.runs, kind: .file(filenameStartUnit: filenameStartUnit),
      hasUnsafe: builder.hasUnsafe)
  }

  private static func splitFilePath(_ pathAfterRoot: Substring) -> (Substring, Substring) {
    let searchRange: Substring =
      pathAfterRoot.last == "/" ? pathAfterRoot.dropLast() : pathAfterRoot
    guard let lastSlash = searchRange.lastIndex(of: "/") else {
      return (pathAfterRoot[..<pathAfterRoot.startIndex], pathAfterRoot)
    }
    let nameStart = pathAfterRoot.index(after: lastSlash)
    return (pathAfterRoot[..<nameStart], pathAfterRoot[nameStart...])
  }

  private static func parseOther(_ raw: String) -> LinkHoverDisplay {
    var builder = RunBuilder()
    builder.append(raw[...], tone: .primary)
    return LinkHoverDisplay(runs: builder.runs, kind: .other, hasUnsafe: builder.hasUnsafe)
  }

  private static func hasASCIIPrefix(_ text: String, _ lowerPrefix: String) -> Bool {
    var a = text.utf8.makeIterator()
    for expected in lowerPrefix.utf8 {
      guard let actual = a.next() else { return false }
      let lowered = (actual >= 65 && actual <= 90) ? actual + 32 : actual
      if lowered != expected { return false }
    }
    return true
  }

  // MARK: - 計測・省略

  private static func expandUnits(_ display: LinkHoverDisplay) -> [Unit] {
    var units: [Unit] = []
    for run in display.runs {
      if run.tone == .unsafe {
        units.append(Unit(text: run.text, tone: .unsafe, width: measure(run.text, tone: .unsafe)))
      } else {
        for ch in run.text {
          let s = String(ch)
          units.append(Unit(text: s, tone: run.tone, width: measure(s, tone: run.tone)))
        }
      }
    }
    return units
  }

  private static func measure(_ text: String, tone: LinkHoverDisplay.Tone) -> CGFloat {
    let font = tone == .unsafe ? Theme.Typography.caption : Theme.Typography.codeSmall
    return (text as NSString).size(withAttributes: [.font: font]).width
  }

  private static func splitBudget(
    _ budget: CGFloat, kind: LinkHoverDisplay.Kind, units: [Unit], minSideCap: CGFloat = 96
  ) -> (head: CGFloat, tail: CGFloat) {
    switch kind {
    case .web(let authorityEndUnit):
      let end = min(authorityEndUnit, units.count)
      let authorityWidth = units[0..<end].reduce(CGFloat(0)) { $0 + $1.width }
      return prioritizeLeading(authorityWidth, budget: budget, minTrailingCap: minSideCap)
    case .file(let filenameStartUnit):
      let start = min(filenameStartUnit, units.count)
      let filenameWidth = units[start..<units.count].reduce(CGFloat(0)) { $0 + $1.width }
      return prioritizeTrailing(filenameWidth, budget: budget, minLeadingCap: minSideCap)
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

  private static func fitWithMiddleUnsafe(
    units: [Unit], unsafeIndex: Int, kind: LinkHoverDisplay.Kind,
    maxTextWidth: CGFloat, ellipsis: Unit
  ) -> [Unit] {
    let unsafeUnit = units[unsafeIndex]
    let leftAll = Array(units[0..<unsafeIndex])
    let rightAll = Array(units[(unsafeIndex + 1)..<units.count])
    let remaining = max(0, maxTextWidth - unsafeUnit.width - ellipsis.width * 2)

    let (leftBudget, rightBudget): (CGFloat, CGFloat)
    switch kind {
    case .web(let authorityEndUnit):
      let end = min(authorityEndUnit, leftAll.count)
      let width = leftAll[0..<end].reduce(CGFloat(0)) { $0 + $1.width }
      (leftBudget, rightBudget) = prioritizeLeading(width, budget: remaining, minTrailingCap: 72)
    case .file(let filenameStartUnit):
      let start = max(0, filenameStartUnit - (unsafeIndex + 1))
      let width =
        start < rightAll.count
        ? rightAll[start..<rightAll.count].reduce(CGFloat(0)) { $0 + $1.width } : 0
      (leftBudget, rightBudget) = prioritizeTrailing(width, budget: remaining, minLeadingCap: 72)
    case .other:
      (leftBudget, rightBudget) = (remaining * 0.55, remaining * 0.45)
    }

    let leftCount = takeCount(leftAll, maxCount: leftAll.count, budget: leftBudget)
    let rightCount = takeCount(rightAll.reversed(), maxCount: rightAll.count, budget: rightBudget)

    var out: [Unit] = []
    out.append(contentsOf: leftAll[0..<leftCount])
    if leftCount < leftAll.count { out.append(ellipsis) }
    out.append(unsafeUnit)
    if rightCount < rightAll.count { out.append(ellipsis) }
    out.append(contentsOf: rightAll[(rightAll.count - rightCount)..<rightAll.count])
    return out
  }

  private static func takeCount(
    _ units: some Sequence<Unit>, maxCount: Int, budget: CGFloat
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

  private static func mergeRuns(_ units: [Unit]) -> [LinkHoverDisplay.Run] {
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

/// ホバーチップの配置隅・許容幅を決める純ロジック（AppKit 非 flipped 座標系: 左下原点）。
enum LinkHoverPlacement {
  enum Corner: Equatable { case bottomLeft, bottomRight, topLeft }

  struct Result: Equatable {
    let corner: Corner
    let maxWidth: CGFloat
  }

  static let inset: CGFloat = Theme.Space.step
  static let paddingVertical: CGFloat = Theme.Space.tick
  static let paddingHorizontal: CGFloat = 9
  static let cornerRadius: CGFloat = 7
  static let avoidanceMarginX: CGFloat = 12
  static let avoidanceBandHeight: CGFloat = 44
  static let toastReservedTrailing: CGFloat =
    UpdateToastView.cardWidth + Theme.Space.bar + Theme.Space.step
  static let minReadableWidth: CGFloat = 280
  static let horizontalChrome: CGFloat = paddingHorizontal * 2 + Theme.Stroke.hairline * 2 + 2

  /// ポインタ座標・ビューポート寸法・推定チップ幅・更新トースト可視から配置隅と許容幅を決める。
  static func resolve(
    pointer: NSPoint, viewportSize: CGSize, estimatedChipWidth: CGFloat, toastVisible: Bool
  ) -> Result {
    let fullMaxWidth = max(0, viewportSize.width - inset * 2)
    let blMaxWidthWithToast = max(0, viewportSize.width - inset - toastReservedTrailing)
    let blMaxWidth = toastVisible ? blMaxWidthWithToast : fullMaxWidth
    let minNeed = min(estimatedChipWidth, minReadableWidth)

    if pointer.y > avoidanceBandHeight {
      if toastVisible && blMaxWidthWithToast < minNeed {
        return Result(corner: .topLeft, maxWidth: fullMaxWidth)
      }
      return Result(corner: .bottomLeft, maxWidth: blMaxWidth)
    }

    let leftAvailable = max(0, pointer.x - inset - avoidanceMarginX)
    let rightAvailable = max(0, viewportSize.width - inset - pointer.x - avoidanceMarginX)
    let effectiveBLCap = min(blMaxWidth, leftAvailable)

    if estimatedChipWidth <= effectiveBLCap && (!toastVisible || blMaxWidthWithToast >= minNeed) {
      return Result(corner: .bottomLeft, maxWidth: blMaxWidth)
    }
    if effectiveBLCap >= minNeed && (toastVisible || effectiveBLCap >= rightAvailable) {
      return Result(corner: .bottomLeft, maxWidth: effectiveBLCap)
    }
    if !toastVisible && rightAvailable >= minNeed {
      return Result(corner: .bottomRight, maxWidth: min(fullMaxWidth, rightAvailable))
    }
    return Result(corner: .topLeft, maxWidth: fullMaxWidth)
  }
}
