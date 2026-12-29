import Foundation

enum TextSanitizer {
  static let defaultTitleLimit = 200

  static func isTagScalar(_ scalar: UnicodeScalar) -> Bool {
    (0xE0000...0xE007F).contains(scalar.value)
  }

  static func isDocumentHiddenScalar(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x200D, 0xFE0E, 0xFE0F:
      return false
    case 0xFFF9...0xFFFC:
      return true
    default:
      break
    }
    if isTagScalar(scalar) { return true }
    let props = scalar.properties
    return props.isDefaultIgnorableCodePoint || props.isBidiControl
  }

  static func isInlineBreak(
    _ scalar: UnicodeScalar,
    category: Unicode.GeneralCategory
  ) -> Bool {
    if scalar == "\n" || scalar == "\r" || scalar == "\t" { return true }
    return category == .lineSeparator || category == .paragraphSeparator
  }

  static func sanitizeTitle(_ raw: String, limit: Int = defaultTitleLimit) -> String {
    guard !raw.isEmpty, limit > 0 else { return "" }
    let maxScanned = limit.multipliedReportingOverflow(by: 8).overflow ? Int.max : limit * 8
    var scalars: [UnicodeScalar] = []
    let estimatedCount = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    scalars.reserveCapacity(min(estimatedCount, limit))
    let view = raw.unicodeScalars
    var index = view.startIndex
    var scanned = 0
    var pendingSpace = false

    while index < view.endIndex {
      if scanned >= maxScanned { return trimmedTitle(scalars) }
      let scalar = view[index]
      scanned += 1
      if scalar.value == 0x1B {
        index = skipEscapeSequence(
          in: view, from: index, scanned: &scanned, maxScanned: maxScanned)
        continue
      }
      index = view.index(after: index)
      if scalars.isEmpty && CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
      switch classifyTitleScalar(scalar) {
      case .ignore:
        continue
      case .space:
        if !scalars.isEmpty { pendingSpace = true }
      case .keep(let kept):
        if !appendTitleScalar(kept, limit: limit, scalars: &scalars, pendingSpace: &pendingSpace) {
          return trimmedTitle(scalars)
        }
      }
    }

    return trimmedTitle(scalars)
  }

  static func sanitizeOptionalTitle(_ raw: String?, limit: Int = defaultTitleLimit) -> String? {
    guard let raw else { return nil }
    let cleaned = sanitizeTitle(raw, limit: limit)
    return cleaned.isEmpty ? nil : cleaned
  }

  static func skipEscapeSequence(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index {
    let next = scalars.index(after: start)
    guard next < scalars.endIndex, scanned < maxScanned else { return next }
    let scannedAfterESC = scanned
    scanned += 1
    let lead = scalars[next].value
    switch lead {
    case 0x5B:
      return skipCSI(
        in: scalars, from: scalars.index(after: next), scanned: &scanned, maxScanned: maxScanned)
    case 0x5D:
      if let end = skipStringTerminated(
        in: scalars, from: scalars.index(after: next), allowBEL: true,
        scanned: &scanned, maxScanned: maxScanned)
      {
        return end
      }
      scanned = scannedAfterESC
      return next
    case 0x50, 0x58, 0x5E, 0x5F:
      if let end = skipStringTerminated(
        in: scalars, from: scalars.index(after: next), allowBEL: false,
        scanned: &scanned, maxScanned: maxScanned)
      {
        return end
      }
      scanned = scannedAfterESC
      return next
    case 0x20...0x2F:
      var cursor = scalars.index(after: next)
      while cursor < scalars.endIndex, scanned < maxScanned,
        (0x20...0x2F).contains(scalars[cursor].value)
      {
        cursor = scalars.index(after: cursor)
        scanned += 1
      }
      if scanned < maxScanned, cursor < scalars.endIndex {
        scanned += 1
        return scalars.index(after: cursor)
      }
      return cursor
    case 0x30...0x7E:
      return scalars.index(after: next)
    default:
      return next
    }
  }

  private enum TitleScalarAction {
    case ignore
    case space
    case keep(UnicodeScalar)
  }

  private static func classifyTitleScalar(_ scalar: UnicodeScalar) -> TitleScalarAction {
    let props = scalar.properties
    if isInlineBreak(scalar, category: props.generalCategory) { return .space }
    if isDocumentHiddenScalar(scalar) { return .ignore }
    if props.generalCategory == .control { return .ignore }
    return .keep(scalar)
  }

  private static func appendTitleScalar(
    _ scalar: UnicodeScalar,
    limit: Int,
    scalars: inout [UnicodeScalar],
    pendingSpace: inout Bool
  ) -> Bool {
    if pendingSpace, scalars.count < limit {
      scalars.append(" ")
      pendingSpace = false
    }
    if scalars.count >= limit {
      return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
    scalars.append(scalar)
    return true
  }

  private static func trimmedTitle(_ scalars: [UnicodeScalar]) -> String {
    String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func skipCSI(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index {
    var cursor = start
    while cursor < scalars.endIndex, scanned < maxScanned,
      (0x30...0x3F).contains(scalars[cursor].value)
    {
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    while cursor < scalars.endIndex, scanned < maxScanned,
      (0x20...0x2F).contains(scalars[cursor].value)
    {
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    if cursor < scalars.endIndex, scanned < maxScanned,
      (0x40...0x7E).contains(scalars[cursor].value)
    {
      scanned += 1
      return scalars.index(after: cursor)
    }
    return cursor
  }

  private static func skipStringTerminated(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    allowBEL: Bool,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index? {
    var cursor = start
    while cursor < scalars.endIndex, scanned < maxScanned {
      let value = scalars[cursor].value
      scanned += 1
      if allowBEL, value == 0x07 { return scalars.index(after: cursor) }
      if value == 0x1B {
        let afterESC = scalars.index(after: cursor)
        if afterESC < scalars.endIndex, scanned < maxScanned, scalars[afterESC].value == 0x5C {
          scanned += 1
          return scalars.index(after: afterESC)
        }
        return nil
      }
      if value == 0x18 || value == 0x1A || value == 0x0A || value == 0x0D {
        return nil
      }
      cursor = scalars.index(after: cursor)
    }
    return nil
  }
}
