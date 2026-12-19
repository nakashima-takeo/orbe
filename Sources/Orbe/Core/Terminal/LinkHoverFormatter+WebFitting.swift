import Foundation

/// Web URL の構造保護中央省略（`userinfo@` 有無・空 `userinfo`・長サブドメイン偽装を統一処理）。
struct WebFitter {
  let units: [LinkHoverFormatter.Unit]
  let scheme: [LinkHoverFormatter.Unit]
  let userinfoBody: [LinkHoverFormatter.Unit]
  let atUnit: LinkHoverFormatter.Unit?
  let hostPort: [LinkHoverFormatter.Unit]
  let atHost: [LinkHoverFormatter.Unit]
  let rest: [LinkHoverFormatter.Unit]
  let authorityEnd: Int
  let ellipsis: LinkHoverFormatter.Unit

  init(
    units: [LinkHoverFormatter.Unit],
    schemeEnd: Int, hostStart: Int, authorityEnd: Int,
    ellipsis: LinkHoverFormatter.Unit
  ) {
    self.units = units
    self.authorityEnd = authorityEnd
    self.ellipsis = ellipsis
    scheme = Array(units[0..<schemeEnd])
    if hostStart > schemeEnd {
      let atIndex = hostStart - 1
      userinfoBody = Array(units[schemeEnd..<atIndex])
      atUnit = units[atIndex]
      atHost = Array(units[atIndex..<authorityEnd])
    } else {
      userinfoBody = []
      atUnit = nil
      atHost = Array(units[hostStart..<authorityEnd])
    }
    hostPort = Array(units[hostStart..<authorityEnd])
    rest = Array(units[authorityEnd..<units.count])
  }

  func fit(budget: CGFloat, hasUnsafe: Bool) -> [LinkHoverFormatter.Unit] {
    let primary = fitPrimary(budget: budget)
    let materialized = primary.materialize(ellipsis: ellipsis)
    guard hasUnsafe, !materialized.contains(where: { $0.tone == .unsafe }) else {
      return materialized
    }
    return injectUnsafe(budget: budget, fallback: materialized)
  }

  /// 4 段統一フォールバック:
  /// 0. 全先頭（scheme + userinfo + hostPort）保持＋rest 中央省略
  /// 1. userinfo 省略（scheme + … + @hostPort）＋rest 末尾
  /// 2. scheme 省略（… + atHost）＋rest 末尾
  /// 3. サブドメイン先頭側省略（登録ドメイン・TLD・ポート末尾優先）＋非空 rest の末尾 …
  private func fitPrimary(budget: CGFloat) -> LinkHoverPieceBuilder {
    let prefix = units[0..<authorityEnd]
    let prefixWidth = LinkHoverFormatter.totalWidth(prefix)
    let restMin: CGFloat = rest.isEmpty ? 0 : ellipsis.width

    if prefixWidth + restMin <= budget {
      return fitKeepingFullPrefix(prefix: prefix, prefixWidth: prefixWidth, budget: budget)
    }

    if !userinfoBody.isEmpty {
      var withScheme = LinkHoverPieceBuilder()
      withScheme.append(scheme)
      withScheme.appendEllipsis()
      withScheme.append(atHost)
      let width = LinkHoverFormatter.pieceWidth(withScheme.pieces, ellipsis: ellipsis)
      if width + restMin <= budget {
        let restPart = LinkHoverFormatter.fitTrailingRest(
          rest, budget: budget - width, keepLeading: true, ellipsis: ellipsis)
        withScheme.append(restPart)
        return withScheme
      }
    }

    var noScheme = LinkHoverPieceBuilder()
    noScheme.appendEllipsis()
    noScheme.append(atHost)
    let noSchemeWidth = LinkHoverFormatter.pieceWidth(noScheme.pieces, ellipsis: ellipsis)
    if noSchemeWidth + restMin <= budget {
      let restPart = LinkHoverFormatter.fitTrailingRest(
        rest, budget: budget - noSchemeWidth, keepLeading: true, ellipsis: ellipsis)
      noScheme.append(restPart)
      return noScheme
    }

    var tight = LinkHoverPieceBuilder()
    tight.append(fitHostTailPriority(hasTrailingRest: !rest.isEmpty, budget: budget))
    return tight
  }

  private func fitKeepingFullPrefix(
    prefix: ArraySlice<LinkHoverFormatter.Unit>, prefixWidth: CGFloat, budget: CGFloat
  ) -> LinkHoverPieceBuilder {
    var b = LinkHoverPieceBuilder()
    if LinkHoverFormatter.totalWidth(units) <= budget {
      b.append(units)
      return b
    }
    let inner = max(0, budget - ellipsis.width)
    let minTrailing = min(inner * 0.30, 96)
    let balancedHead = min(max(prefixWidth, inner * 0.55), max(0, inner - minTrailing))
    let headBudget = max(prefixWidth, balancedHead)
    let extraHeadBudget = max(0, headBudget - prefixWidth)
    let tailBudget = max(0, inner - headBudget)

    let restHead = LinkHoverFormatter.takeCount(rest, maxCount: rest.count, budget: extraHeadBudget)
    let restTail = LinkHoverFormatter.takeCount(
      rest.reversed(), maxCount: rest.count - restHead, budget: tailBudget)
    if restHead + restTail >= rest.count {
      b.append(units)
      return b
    }
    b.append(prefix)
    b.append(rest[0..<restHead])
    b.appendEllipsis()
    b.append(rest[(rest.count - restTail)..<rest.count])
    return b
  }

  /// ホスト自体が収まらないとき、サブドメイン先頭側を省いて登録ドメイン・TLD・ポート側（末尾）を保護する。
  /// ホスト文字を 1 文字も収められない極小幅では空配列を返し、無意味な単独 `…` を作らない。
  fileprivate func fitHostTailPriority(
    hasTrailingRest: Bool, budget: CGFloat
  ) -> [LinkHoverPiece] {
    var leading = LinkHoverPieceBuilder()
    leading.appendEllipsis()
    if let atUnit {
      leading.append(atUnit)
      leading.appendEllipsis()
    }
    let leadWidth = LinkHoverFormatter.pieceWidth(leading.pieces, ellipsis: ellipsis)
    let trailWidth: CGFloat = hasTrailingRest ? ellipsis.width : 0
    let tailBudget = budget - leadWidth - trailWidth
    if tailBudget > 0 {
      let count = LinkHoverFormatter.takeCount(
        hostPort.reversed(), maxCount: hostPort.count, budget: tailBudget)
      if count > 0 {
        leading.append(hostPort[(hostPort.count - count)..<hostPort.count])
        if hasTrailingRest { leading.appendEllipsis() }
        return leading.pieces
      }
    }
    // 末尾 `…` を優先してホストが 0 文字になる極狭幅ではホスト末尾 1 文字以上を優先する。
    let fallbackBudget = budget - leadWidth
    if fallbackBudget > 0 {
      let count = LinkHoverFormatter.takeCount(
        hostPort.reversed(), maxCount: hostPort.count, budget: fallbackBudget)
      if count > 0 {
        leading.append(hostPort[(hostPort.count - count)..<hostPort.count])
        return leading.pieces
      }
    }
    return []
  }
}

// MARK: - 省略区間へ落ちた危険文字の単方向露出（循環なし）

extension WebFitter {
  fileprivate func injectUnsafe(
    budget: CGFloat, fallback: [LinkHoverFormatter.Unit]
  ) -> [LinkHoverFormatter.Unit] {
    if let idx = userinfoBody.firstIndex(where: { $0.tone == .unsafe }) {
      return placeUnsafeInUserinfo(at: idx, budget: budget)
    }
    if let idx = hostPort.firstIndex(where: { $0.tone == .unsafe }) {
      return placeUnsafeInHost(at: idx, budget: budget)
    }
    if let idx = rest.firstIndex(where: { $0.tone == .unsafe }) {
      return placeUnsafeInRest(at: idx, budget: budget)
    }
    return fallback
  }

  private func placeUnsafeInUserinfo(at idx: Int, budget: CGFloat) -> [LinkHoverFormatter.Unit] {
    let u = userinfoBody[idx]
    let restMin: CGFloat = rest.isEmpty ? 0 : ellipsis.width

    var withScheme = LinkHoverPieceBuilder()
    withScheme.append(scheme)
    if idx > 0 { withScheme.appendEllipsis() }
    withScheme.append(u)
    if idx + 1 < userinfoBody.count { withScheme.appendEllipsis() }
    withScheme.append(atHost)
    if let built = appendRestIfFits(base: withScheme, tail: rest, keepLeading: true, budget: budget)
    {
      return built
    }

    var noScheme = LinkHoverPieceBuilder()
    noScheme.appendEllipsis()
    noScheme.append(u)
    if idx + 1 < userinfoBody.count { noScheme.appendEllipsis() }
    noScheme.append(atHost)
    if let built = appendRestIfFits(base: noScheme, tail: rest, keepLeading: true, budget: budget) {
      return built
    }

    var tight = LinkHoverPieceBuilder()
    tight.appendEllipsis()
    tight.append(u)
    let rem = max(0, budget - LinkHoverFormatter.pieceWidth(tight.pieces, ellipsis: ellipsis))
    tight.append(fitHostTailPriority(hasTrailingRest: restMin > 0, budget: rem))
    return tight.materialize(ellipsis: ellipsis)
  }

  private func placeUnsafeInHost(at idx: Int, budget: CGFloat) -> [LinkHoverFormatter.Unit] {
    let u = hostPort[idx]
    let afterHost = Array(hostPort[(idx + 1)...])
    let restMin: CGFloat = rest.isEmpty ? 0 : ellipsis.width

    var head = LinkHoverPieceBuilder()
    head.appendEllipsis()
    if let atUnit {
      head.append(atUnit)
      if idx > 0 { head.appendEllipsis() }
    }
    head.append(u)
    if LinkHoverFormatter.pieceWidth(head.pieces, ellipsis: ellipsis) > budget {
      head = LinkHoverPieceBuilder()
      head.appendEllipsis()
      head.append(u)
    }
    let rem = max(0, budget - LinkHoverFormatter.pieceWidth(head.pieces, ellipsis: ellipsis))

    if afterHost.isEmpty {
      head.append(
        LinkHoverFormatter.fitTrailingRest(rest, budget: rem, keepLeading: true, ellipsis: ellipsis)
      )
      return head.materialize(ellipsis: ellipsis)
    }
    let afterHostWidth = LinkHoverFormatter.totalWidth(afterHost)
    if afterHostWidth + restMin <= rem {
      head.append(afterHost)
      head.append(
        LinkHoverFormatter.fitTrailingRest(
          rest, budget: rem - afterHostWidth, keepLeading: true, ellipsis: ellipsis))
      return head.materialize(ellipsis: ellipsis)
    }
    let tailAvail = rem - ellipsis.width - restMin
    if tailAvail > 0 {
      let count = LinkHoverFormatter.takeCount(
        afterHost.reversed(), maxCount: afterHost.count, budget: tailAvail)
      if count > 0 {
        head.appendEllipsis()
        head.append(afterHost[(afterHost.count - count)..<afterHost.count])
        if !rest.isEmpty { head.appendEllipsis() }
        return head.materialize(ellipsis: ellipsis)
      }
    }
    if rem > ellipsis.width {
      let count = LinkHoverFormatter.takeCount(
        afterHost.reversed(), maxCount: afterHost.count, budget: rem - ellipsis.width)
      head.appendEllipsis()
      if count > 0 {
        head.append(afterHost[(afterHost.count - count)..<afterHost.count])
      }
    }
    return head.materialize(ellipsis: ellipsis)
  }

  private func placeUnsafeInRest(at idx: Int, budget: CGFloat) -> [LinkHoverFormatter.Unit] {
    let u = rest[idx]
    let beforeU = Array(rest[0..<idx])
    let after = Array(rest[(idx + 1)...])
    let afterMin: CGFloat = after.isEmpty ? 0 : ellipsis.width

    // 段 0: 全先頭（scheme + userinfo + hostPort）を完全保護しつつ u と前後を配分。
    let prefix = units[0..<authorityEnd]
    var fullBase = LinkHoverPieceBuilder()
    fullBase.append(prefix)
    if !beforeU.isEmpty { fullBase.appendEllipsis() }
    fullBase.append(u)
    let fullBaseWidth = LinkHoverFormatter.pieceWidth(fullBase.pieces, ellipsis: ellipsis)
    if fullBaseWidth + afterMin <= budget {
      return expandRestAroundUnsafe(
        prefix: prefix, beforeU: beforeU, unsafeUnit: u, after: after, budget: budget)
    }

    // 段 1: userinfo を畳んで scheme + … + @hostPort + … + u + after。
    if !userinfoBody.isEmpty {
      var withScheme = LinkHoverPieceBuilder()
      withScheme.append(scheme)
      withScheme.appendEllipsis()
      withScheme.append(atHost)
      if !beforeU.isEmpty { withScheme.appendEllipsis() }
      withScheme.append(u)
      if let built = appendRestIfFits(
        base: withScheme, tail: after, keepLeading: false, budget: budget)
      {
        return built
      }
    }

    // 段 2: scheme を畳んで … + atHost + … + u + after。
    var noScheme = LinkHoverPieceBuilder()
    noScheme.appendEllipsis()
    noScheme.append(atHost)
    if !beforeU.isEmpty { noScheme.appendEllipsis() }
    noScheme.append(u)
    if let built = appendRestIfFits(base: noScheme, tail: after, keepLeading: false, budget: budget)
    {
      return built
    }

    // 段 3: ホスト末尾優先 + … + u + (after 非空なら …)。
    var uSuffix = LinkHoverPieceBuilder()
    uSuffix.appendEllipsis()
    uSuffix.append(u)
    if !after.isEmpty { uSuffix.appendEllipsis() }
    let suffixWidth = LinkHoverFormatter.pieceWidth(uSuffix.pieces, ellipsis: ellipsis)
    let keptHost = fitHostTailPriority(
      hasTrailingRest: false, budget: max(0, budget - suffixWidth))
    var tight = LinkHoverPieceBuilder()
    tight.append(keptHost)
    tight.append(uSuffix.pieces)
    return tight.materialize(ellipsis: ellipsis)
  }

  private func expandRestAroundUnsafe(
    prefix: ArraySlice<LinkHoverFormatter.Unit>,
    beforeU: [LinkHoverFormatter.Unit],
    unsafeUnit: LinkHoverFormatter.Unit,
    after: [LinkHoverFormatter.Unit],
    budget: CGFloat
  ) -> [LinkHoverFormatter.Unit] {
    let fixedWidth = LinkHoverFormatter.totalWidth(prefix) + unsafeUnit.width
    let leftEllipsis = beforeU.isEmpty ? 0 : ellipsis.width
    let rightEllipsis = after.isEmpty ? 0 : ellipsis.width
    let extra = max(0, budget - fixedWidth - leftEllipsis - rightEllipsis)
    let afterTotal = LinkHoverFormatter.totalWidth(after)
    let rightTarget =
      after.isEmpty ? 0 : min(afterTotal, max(extra * 0.55, min(extra, 72)))
    let leftTarget = max(0, extra - rightTarget)
    let leftCount = LinkHoverFormatter.takeCount(
      beforeU, maxCount: beforeU.count, budget: leftTarget)
    let usedLeft =
      LinkHoverFormatter.totalWidth(beforeU[0..<leftCount])
      + (leftCount < beforeU.count ? ellipsis.width : 0)
    let remRight = max(0, budget - fixedWidth - usedLeft)

    var b = LinkHoverPieceBuilder()
    b.append(prefix)
    b.append(beforeU[0..<leftCount])
    if leftCount < beforeU.count { b.appendEllipsis() }
    b.append(unsafeUnit)
    b.append(
      LinkHoverFormatter.fitTrailingRest(
        after, budget: remRight, keepLeading: false, ellipsis: ellipsis))
    return b.materialize(ellipsis: ellipsis)
  }

  /// `base` + 非空 `tail` の最小 `…` が `budget` に収まれば `tail` を添えて確定し、超過なら nil。
  private func appendRestIfFits(
    base: LinkHoverPieceBuilder,
    tail: [LinkHoverFormatter.Unit],
    keepLeading: Bool,
    budget: CGFloat
  ) -> [LinkHoverFormatter.Unit]? {
    let baseWidth = LinkHoverFormatter.pieceWidth(base.pieces, ellipsis: ellipsis)
    let tailMin: CGFloat = tail.isEmpty ? 0 : ellipsis.width
    guard baseWidth + tailMin <= budget else { return nil }
    var out = base
    out.append(
      LinkHoverFormatter.fitTrailingRest(
        tail, budget: budget - baseWidth, keepLeading: keepLeading, ellipsis: ellipsis))
    return out.materialize(ellipsis: ellipsis)
  }
}
