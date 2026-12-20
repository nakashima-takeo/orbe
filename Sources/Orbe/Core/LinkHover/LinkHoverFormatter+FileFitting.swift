import Foundation

/// `file://` URL の構造保護中央省略。
/// クエリ／フラグメントを除いたファイル名セグメントを最優先保護し、非空ホスト付き（`file://<host>/...`）は
/// 先頭側のホスト名も優先保護したうえで、クエリ／フラグメントを余剰幅で表示する。
struct FileFitter {
  let units: [LinkHoverFormatter.Unit]
  let hasRemoteHost: Bool
  let scheme: [LinkHoverFormatter.Unit]
  let hostOnly: [LinkHoverFormatter.Unit]
  let hostBlock: [LinkHoverFormatter.Unit]
  let middleDir: [LinkHoverFormatter.Unit]
  let filename: [LinkHoverFormatter.Unit]
  let suffix: [LinkHoverFormatter.Unit]
  let filenameStart: Int
  let filenameEnd: Int
  let ellipsis: LinkHoverFormatter.Unit

  init(
    units: [LinkHoverFormatter.Unit],
    hostEnd: Int, filenameStart: Int, filenameEnd: Int,
    ellipsis: LinkHoverFormatter.Unit
  ) {
    self.units = units
    self.filenameStart = filenameStart
    self.filenameEnd = filenameEnd
    self.ellipsis = ellipsis
    hasRemoteHost = hostEnd > 0
    if hostEnd > 0 {
      let schemeLen = min(7, hostEnd)
      scheme = Array(units[0..<schemeLen])
      hostOnly = Array(units[schemeLen..<hostEnd])
      hostBlock = Array(units[0..<hostEnd])
      middleDir = Array(units[hostEnd..<filenameStart])
    } else {
      let prefixEnd = min(8, filenameStart)
      scheme = Array(units[0..<prefixEnd])
      hostOnly = []
      hostBlock = scheme
      middleDir = Array(units[prefixEnd..<filenameStart])
    }
    filename = Array(units[filenameStart..<filenameEnd])
    suffix = Array(units[filenameEnd..<units.count])
  }

  func fit(budget: CGFloat, hasUnsafe: Bool) -> [LinkHoverFormatter.Unit] {
    let primary = fitPrimary(budget: budget)
    let materialized = primary.materialize(ellipsis: ellipsis)
    guard hasUnsafe, !materialized.contains(where: { $0.tone == .unsafe }) else {
      return materialized
    }
    return injectUnsafe(budget: budget, fallback: materialized)
  }

  private func fitPrimary(budget: CGFloat) -> LinkHoverPieceBuilder {
    let path = units[0..<filenameEnd]
    let pathWidth = LinkHoverFormatter.totalWidth(path)
    let suffixMin: CGFloat = suffix.isEmpty ? 0 : ellipsis.width

    if LinkHoverFormatter.totalWidth(units) <= budget {
      var b = LinkHoverPieceBuilder()
      b.append(units)
      return b
    }
    // パス全体（ホスト＋親ディレクトリ＋ファイル名）が収まる場合は、残幅でクエリ／フラグメントを収める。
    if !suffix.isEmpty, pathWidth + suffixMin <= budget {
      var b = LinkHoverPieceBuilder()
      b.append(path)
      b.append(
        LinkHoverFormatter.fitTrailingRest(
          suffix, budget: budget - pathWidth, keepLeading: true, ellipsis: ellipsis))
      return b
    }

    // 段 1: hostBlock（file:/// または file://<host>）と filename を両方完全保護し、余剰で dir・suffix を配分。
    let dirEllipsis: CGFloat = middleDir.isEmpty ? 0 : ellipsis.width
    let hostBlockWidth = LinkHoverFormatter.totalWidth(hostBlock)
    let fileWidth = LinkHoverFormatter.totalWidth(filename)
    let coreWidth = hostBlockWidth + dirEllipsis + fileWidth + suffixMin
    if coreWidth <= budget {
      return fitWithHostAndFilename(
        hostBlockWidth: hostBlockWidth, fileWidth: fileWidth, dirEllipsis: dirEllipsis,
        budget: budget)
    }

    // 段 2: 非空ホストがある場合は `file://` を畳んでホストとファイル名の双方を守る。
    if hasRemoteHost {
      return fitRemoteTight(fileWidth: fileWidth, suffixMin: suffixMin, budget: budget)
    }

    // 段 3: 空ホストで `file:///…<filename>` すら収まらない狭幅はファイル名を最優先保護する。
    return fitFilenameTight(suffixMin: suffixMin, budget: budget)
  }

  private func fitWithHostAndFilename(
    hostBlockWidth: CGFloat, fileWidth: CGFloat, dirEllipsis: CGFloat, budget: CGFloat
  ) -> LinkHoverPieceBuilder {
    let avail = max(0, budget - hostBlockWidth - dirEllipsis - fileWidth)
    let dirTotal = LinkHoverFormatter.totalWidth(middleDir)
    let suffixTotal = LinkHoverFormatter.totalWidth(suffix)

    let dirBudget: CGFloat
    if suffix.isEmpty {
      dirBudget = avail
    } else {
      let suffixShare = min(suffixTotal, max(ellipsis.width, avail * 0.50))
      dirBudget = min(dirTotal, max(0, avail - suffixShare))
    }

    var b = LinkHoverPieceBuilder()
    b.append(hostBlock)
    if !middleDir.isEmpty {
      let leftCount = LinkHoverFormatter.takeCount(
        middleDir, maxCount: middleDir.count, budget: dirBudget * 0.55)
      let rightCount = LinkHoverFormatter.takeCount(
        middleDir.reversed(), maxCount: middleDir.count - leftCount, budget: dirBudget * 0.45)
      if leftCount + rightCount >= middleDir.count {
        b.append(middleDir)
      } else {
        b.append(middleDir[0..<leftCount])
        b.appendEllipsis()
        b.append(middleDir[(middleDir.count - rightCount)..<middleDir.count])
      }
    }
    b.append(filename)
    if !suffix.isEmpty {
      let rem = max(0, budget - LinkHoverFormatter.pieceWidth(b.pieces, ellipsis: ellipsis))
      b.append(
        LinkHoverFormatter.fitTrailingRest(
          suffix, budget: rem, keepLeading: true, ellipsis: ellipsis))
    }
    return b
  }

  private func fitRemoteTight(
    fileWidth: CGFloat, suffixMin: CGFloat, budget: CGFloat
  ) -> LinkHoverPieceBuilder {
    var noScheme = LinkHoverPieceBuilder()
    noScheme.appendEllipsis()
    noScheme.append(hostOnly)
    if !middleDir.isEmpty { noScheme.appendEllipsis() }
    noScheme.append(filename)
    let noSchemeWidth = LinkHoverFormatter.pieceWidth(noScheme.pieces, ellipsis: ellipsis)
    if noSchemeWidth + suffixMin <= budget {
      noScheme.append(
        LinkHoverFormatter.fitTrailingRest(
          suffix, budget: budget - noSchemeWidth, keepLeading: true, ellipsis: ellipsis))
      return noScheme
    }

    // ホストとファイル名の双方が長いときは、ホスト末尾（ドメイン側）とファイル名を分け合って残す。
    let sepWidth = ellipsis.width * 2 + suffixMin
    let avail = max(0, budget - sepWidth)
    let hostTotal = LinkHoverFormatter.totalWidth(hostOnly)
    let fileBudget = min(fileWidth, max(avail * 0.55, avail - min(hostTotal, 140)))
    let hostBudget = max(0, avail - fileBudget)
    let hostCount = LinkHoverFormatter.takeCount(
      hostOnly.reversed(), maxCount: hostOnly.count, budget: hostBudget)

    var b = LinkHoverPieceBuilder()
    if hostCount > 0 {
      b.appendEllipsis()
      b.append(hostOnly[(hostOnly.count - hostCount)..<hostOnly.count])
    }
    b.appendEllipsis()
    appendTruncatedFilename(into: &b, budget: fileBudget)
    if !suffix.isEmpty,
      LinkHoverFormatter.pieceWidth(b.pieces, ellipsis: ellipsis) + ellipsis.width <= budget
    {
      b.appendEllipsis()
    }
    return b
  }

  private func fitFilenameTight(suffixMin: CGFloat, budget: CGFloat) -> LinkHoverPieceBuilder {
    var b = LinkHoverPieceBuilder()
    b.appendEllipsis()
    let fileWidth = LinkHoverFormatter.totalWidth(filename)
    if ellipsis.width + fileWidth + suffixMin <= budget {
      b.append(filename)
      let rem = max(0, budget - ellipsis.width - fileWidth)
      b.append(
        LinkHoverFormatter.fitTrailingRest(
          suffix, budget: rem, keepLeading: true, ellipsis: ellipsis))
      return b
    }
    let inner = max(0, budget - ellipsis.width - suffixMin)
    appendTruncatedFilename(into: &b, budget: inner)
    if !suffix.isEmpty,
      LinkHoverFormatter.pieceWidth(b.pieces, ellipsis: ellipsis) + ellipsis.width <= budget
    {
      b.appendEllipsis()
    }
    return b
  }

  fileprivate func appendTruncatedFilename(
    into builder: inout LinkHoverPieceBuilder, budget: CGFloat
  ) {
    if LinkHoverFormatter.totalWidth(filename) <= budget {
      builder.append(filename)
      return
    }
    guard budget >= ellipsis.width else { return }
    let inner = max(0, budget - ellipsis.width)
    let tailBudget = inner * 0.55
    let headCount = LinkHoverFormatter.takeCount(
      filename, maxCount: filename.count, budget: max(0, inner - tailBudget))
    let tailCount = LinkHoverFormatter.takeCount(
      filename.reversed(), maxCount: filename.count - headCount, budget: tailBudget)
    builder.append(filename[0..<headCount])
    builder.appendEllipsis()
    builder.append(filename[(filename.count - tailCount)..<filename.count])
  }
}

// MARK: - 省略区間へ落ちた危険文字の単方向露出

extension FileFitter {
  fileprivate func injectUnsafe(
    budget: CGFloat, fallback: [LinkHoverFormatter.Unit]
  ) -> [LinkHoverFormatter.Unit] {
    guard let unsafeIdx = units.firstIndex(where: { $0.tone == .unsafe }) else { return fallback }
    let u = units[unsafeIdx]
    let suffixMin: CGFloat = suffix.isEmpty ? 0 : ellipsis.width

    if unsafeIdx < filenameStart {
      return placeUnsafeBeforeFilename(at: unsafeIdx, unit: u, suffixMin: suffixMin, budget: budget)
    }
    if unsafeIdx >= filenameEnd {
      return placeUnsafeInSuffix(at: unsafeIdx - filenameEnd, unit: u, budget: budget)
    }
    return placeUnsafeInFilename(
      at: unsafeIdx - filenameStart, unit: u, suffixMin: suffixMin, budget: budget)
  }

  private func placeUnsafeBeforeFilename(
    at idx: Int, unit: LinkHoverFormatter.Unit, suffixMin: CGFloat, budget: CGFloat
  ) -> [LinkHoverFormatter.Unit] {
    var withHost = LinkHoverPieceBuilder()
    if idx >= hostBlock.count {
      withHost.append(hostBlock)
      if idx > hostBlock.count { withHost.appendEllipsis() }
    } else {
      withHost.appendEllipsis()
    }
    withHost.append(unit)
    if idx + 1 < filenameStart { withHost.appendEllipsis() }
    withHost.append(filename)
    let withHostWidth = LinkHoverFormatter.pieceWidth(withHost.pieces, ellipsis: ellipsis)
    if withHostWidth + suffixMin <= budget {
      withHost.append(
        LinkHoverFormatter.fitTrailingRest(
          suffix, budget: budget - withHostWidth, keepLeading: true, ellipsis: ellipsis))
      return withHost.materialize(ellipsis: ellipsis)
    }

    var compact = LinkHoverPieceBuilder()
    compact.appendEllipsis()
    compact.append(unit)
    if idx + 1 < filenameStart { compact.appendEllipsis() }
    let used = LinkHoverFormatter.pieceWidth(compact.pieces, ellipsis: ellipsis)
    appendTruncatedFilename(into: &compact, budget: max(0, budget - used - suffixMin))
    if !suffix.isEmpty,
      LinkHoverFormatter.pieceWidth(compact.pieces, ellipsis: ellipsis) + ellipsis.width <= budget
    {
      compact.appendEllipsis()
    }
    return compact.materialize(ellipsis: ellipsis)
  }

  private func placeUnsafeInSuffix(
    at idx: Int, unit: LinkHoverFormatter.Unit, budget: CGFloat
  ) -> [LinkHoverFormatter.Unit] {
    let after = Array(suffix[(idx + 1)...])
    let afterMin: CGFloat = after.isEmpty ? 0 : ellipsis.width

    var full = LinkHoverPieceBuilder()
    full.append(hostBlock)
    if !middleDir.isEmpty { full.appendEllipsis() }
    full.append(filename)
    if idx > 0 { full.appendEllipsis() }
    full.append(unit)
    let fullWidth = LinkHoverFormatter.pieceWidth(full.pieces, ellipsis: ellipsis)
    if fullWidth + afterMin <= budget {
      full.append(
        LinkHoverFormatter.fitTrailingRest(
          after, budget: budget - fullWidth, keepLeading: false, ellipsis: ellipsis))
      return full.materialize(ellipsis: ellipsis)
    }

    var noHost = LinkHoverPieceBuilder()
    noHost.appendEllipsis()
    noHost.append(filename)
    if idx > 0 { noHost.appendEllipsis() }
    noHost.append(unit)
    let noHostWidth = LinkHoverFormatter.pieceWidth(noHost.pieces, ellipsis: ellipsis)
    if noHostWidth + afterMin <= budget {
      noHost.append(
        LinkHoverFormatter.fitTrailingRest(
          after, budget: budget - noHostWidth, keepLeading: false, ellipsis: ellipsis))
      return noHost.materialize(ellipsis: ellipsis)
    }

    var tight = LinkHoverPieceBuilder()
    let uTailWidth = ellipsis.width + unit.width + afterMin
    let fileAvail = max(0, budget - ellipsis.width - uTailWidth)
    if fileAvail > 0 {
      tight.appendEllipsis()
      appendTruncatedFilename(into: &tight, budget: fileAvail)
    }
    tight.appendEllipsis()
    tight.append(unit)
    if !after.isEmpty { tight.appendEllipsis() }
    return tight.materialize(ellipsis: ellipsis)
  }

  private func placeUnsafeInFilename(
    at idx: Int, unit: LinkHoverFormatter.Unit, suffixMin: CGFloat, budget: CGFloat
  ) -> [LinkHoverFormatter.Unit] {
    let afterFile = Array(filename[(idx + 1)...])
    var b = LinkHoverPieceBuilder()
    b.appendEllipsis()
    b.append(unit)
    let rem = max(0, budget - LinkHoverFormatter.pieceWidth(b.pieces, ellipsis: ellipsis))
    if LinkHoverFormatter.totalWidth(afterFile) + suffixMin <= rem {
      b.append(afterFile)
      if !suffix.isEmpty { b.appendEllipsis() }
      return b.materialize(ellipsis: ellipsis)
    }
    let tailAvail = rem - ellipsis.width - suffixMin
    if tailAvail > 0 {
      let count = LinkHoverFormatter.takeCount(
        afterFile.reversed(), maxCount: afterFile.count, budget: tailAvail)
      if count > 0 {
        b.appendEllipsis()
        b.append(afterFile[(afterFile.count - count)..<afterFile.count])
      }
    }
    if !suffix.isEmpty,
      LinkHoverFormatter.pieceWidth(b.pieces, ellipsis: ellipsis) + ellipsis.width <= budget
    {
      b.appendEllipsis()
    }
    return b.materialize(ellipsis: ellipsis)
  }
}
