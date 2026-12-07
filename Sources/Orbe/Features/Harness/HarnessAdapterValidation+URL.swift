import Darwin
import Foundation

extension HarnessAdapterURLPolicy {
  /// 制御文字・書式文字・Bidi を除去したうえで、URL の資格情報・クエリ・フラグメントを UTF-8 生バイト探索で剥離して無害化する。
  static func redactForError(
    _ raw: String,
    limit: Int = HarnessTextSanitizer.defaultTitleLimit
  ) -> String {
    let cleaned = stripInvisibleAndLeadingWhitespace(raw)
    var bytes = Array(cleaned.utf8)
    if let authorityStart = firstAuthorityStartIndex(in: bytes) {
      stripAuthorityAndTail(in: &bytes, from: authorityStart)
    } else {
      stripWithoutSchemeAuthority(in: &bytes)
    }
    let redacted = String(validating: bytes, as: UTF8.self) ?? ""
    return HarnessTextSanitizer.sanitizeTitle(redacted, limit: limit)
  }

  private static func stripInvisibleAndLeadingWhitespace(_ raw: String) -> String {
    var view = String.UnicodeScalarView()
    for scalar in raw.unicodeScalars {
      let props = scalar.properties
      if props.isBidiControl { continue }
      switch props.generalCategory {
      case .control, .format, .lineSeparator, .paragraphSeparator:
        continue
      default:
        break
      }
      if view.isEmpty, CharacterSet.whitespacesAndNewlines.contains(scalar) {
        continue
      }
      view.append(scalar)
    }
    return String(view)
  }

  private static func stripAuthorityAndTail(in bytes: inout [UInt8], from authorityStart: Int) {
    let firstSlash = bytes[authorityStart...].firstIndex(where: isSlash) ?? bytes.endIndex
    let firstCut = bytes[authorityStart...].firstIndex(where: isQueryOrFragment) ?? bytes.endIndex
    let authorityEnd = min(firstSlash, firstCut)
    let authority = bytes[authorityStart..<authorityEnd]
    // 削除前に authority を評価し、パスワード内の区切り文字や非 IPv6 非ポート `:` と後続 `@` の曖昧性を全剥離する。
    if bytes[authorityEnd...].contains(0x40),
      firstCut < firstSlash || authority.contains(0x40) || hasNonPortColonOutsideIPv6(authority)
    {
      bytes.removeSubrange(authorityStart...)
      return
    }
    if let atIdx = authority.lastIndex(of: 0x40) {
      bytes.removeSubrange(authorityStart...atIdx)
    }
    if let cutIdx = bytes.firstIndex(where: isQueryOrFragment) {
      bytes.removeSubrange(cutIdx...)
    }
  }

  private static func stripWithoutSchemeAuthority(in bytes: inout [UInt8]) {
    let firstDelimiter =
      bytes.firstIndex { isSlash($0) || isQueryOrFragment($0) } ?? bytes.endIndex
    if bytes[firstDelimiter...].contains(0x40) {
      bytes.removeAll()
      return
    }
    if let atIdx = bytes[..<firstDelimiter].lastIndex(of: 0x40) {
      bytes.removeSubrange(0...atIdx)
    }
    if let cutIdx = bytes.firstIndex(where: isQueryOrFragment) {
      bytes.removeSubrange(cutIdx...)
    }
  }

  private static func firstAuthorityStartIndex(in bytes: [UInt8]) -> Int? {
    if bytes.count >= 2, isSlash(bytes[0]), isSlash(bytes[1]) {
      return bytes.firstIndex { !isSlash($0) } ?? bytes.endIndex
    }
    if let first = bytes.first, isASCIIAlpha(first) {
      var idx = 1
      while idx < bytes.count, isSchemeContinuation(bytes[idx]) { idx += 1 }
      if idx + 1 < bytes.count, bytes[idx] == 0x3A, isSlash(bytes[idx + 1]) {
        return bytes[(idx + 1)...].firstIndex { !isSlash($0) } ?? bytes.endIndex
      }
    }
    let prefixEnd = bytes.firstIndex(where: isQueryOrFragment) ?? bytes.endIndex
    if prefixEnd >= 3 {
      for idx in 0...(prefixEnd - 3)
      where bytes[idx] == 0x3A && isSlash(bytes[idx + 1]) && isSlash(bytes[idx + 2]) {
        if bytes[..<idx].contains(0x40) { return nil }
        return bytes[(idx + 1)...].firstIndex { !isSlash($0) } ?? bytes.endIndex
      }
    }
    return nil
  }

  private static func hasNonPortColonOutsideIPv6(_ authority: ArraySlice<UInt8>) -> Bool {
    if authority.first == 0x5B {
      guard let closeIdx = authority.firstIndex(of: 0x5D) else { return true }
      let inner = authority[authority.index(after: authority.startIndex)..<closeIdx]
      guard isValidIPv6Literal(inner) else { return true }
      let afterClose = authority.index(after: closeIdx)
      if afterClose == authority.endIndex { return false }
      guard authority[afterClose] == 0x3A else { return true }
      return !isValidPort(authority[authority.index(after: afterClose)...])
    }
    guard let colonIdx = authority.firstIndex(of: 0x3A) else { return false }
    guard colonIdx != authority.startIndex else { return true }
    return !isValidPort(authority[authority.index(after: colonIdx)...])
  }

  private static func isValidIPv6Literal(_ bytes: ArraySlice<UInt8>) -> Bool {
    // Darwin の inet_pton(AF_INET6, ...) は `%` 以降の zone ID を受理するため、文字集合を限定する。
    guard !bytes.isEmpty, bytes.allSatisfy(isIPv6LiteralByte) else { return false }
    var cString: [CChar] = []
    cString.reserveCapacity(bytes.count + 1)
    for byte in bytes {
      cString.append(CChar(bitPattern: byte))
    }
    cString.append(0)
    var addr = in6_addr()
    return Darwin.inet_pton(AF_INET6, &cString, &addr) == 1
  }

  private static func isIPv6LiteralByte(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte)
      || (0x61...0x66).contains(byte) || byte == 0x3A || byte == 0x2E
  }

  private static func isValidPort(_ bytes: ArraySlice<UInt8>) -> Bool {
    guard (1...5).contains(bytes.count) else { return false }
    if bytes.count > 1, bytes[bytes.startIndex] == 0x30 { return false }
    var value = 0
    for byte in bytes {
      guard (0x30...0x39).contains(byte) else { return false }
      value = value * 10 + Int(byte - 0x30)
    }
    return value <= 65_535
  }

  private static func isSlash(_ byte: UInt8) -> Bool {
    byte == 0x2F || byte == 0x5C
  }

  private static func isQueryOrFragment(_ byte: UInt8) -> Bool {
    byte == 0x3F || byte == 0x23
  }

  private static func isASCIIAlpha(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }

  private static func isSchemeContinuation(_ byte: UInt8) -> Bool {
    isASCIIAlpha(byte) || (0x30...0x39).contains(byte)
      || byte == 0x2B || byte == 0x2D || byte == 0x2E
  }
}
