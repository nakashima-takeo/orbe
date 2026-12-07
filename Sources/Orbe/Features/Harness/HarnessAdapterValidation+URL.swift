import Foundation

extension HarnessAdapterURLPolicy {
  /// 制御文字・Bidi を除去したうえで、URL の資格情報・クエリ・フラグメントを UTF-8 生バイト探索で剥離して無害化する。
  static func redactForError(
    _ raw: String,
    limit: Int = HarnessTextSanitizer.defaultTitleLimit
  ) -> String {
    let cleaned = stripInvisibleAndLeadingWhitespace(raw)
    var bytes = Array(cleaned.utf8)
    if let authorityStart = firstAuthorityStartIndex(in: bytes) {
      stripAuthorityAndTail(in: &bytes, from: authorityStart)
    } else if let cutIdx = bytes.firstIndex(where: isQueryOrFragment) {
      bytes.removeSubrange(cutIdx...)
    }
    let redacted =
      // swiftlint:disable:next optional_data_string_conversion
      String(validating: bytes, as: UTF8.self) ?? String(decoding: bytes, as: UTF8.self)
    return HarnessTextSanitizer.sanitizeTitle(redacted, limit: limit)
  }

  private static func stripInvisibleAndLeadingWhitespace(_ raw: String) -> String {
    var view = String.UnicodeScalarView()
    for scalar in raw.unicodeScalars {
      let props = scalar.properties
      if props.isBidiControl { continue }
      switch props.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator:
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
    if firstCut < firstSlash {
      if bytes[firstCut...].contains(0x40) {
        // パスワード内の `?`/`#` とパス無し URL のクエリ／フラグメント内 `@` は生バイト上で判別不能のため全剥離する。
        bytes.removeSubrange(authorityStart...)
        return
      }
      if let atIdx = bytes[authorityStart..<firstCut].lastIndex(of: 0x40) {
        bytes.removeSubrange(authorityStart...atIdx)
      }
      if let cutIdx = bytes.firstIndex(where: isQueryOrFragment) {
        bytes.removeSubrange(cutIdx...)
      }
      return
    }

    var updatedFirstSlash = firstSlash
    if let atIdx = bytes[authorityStart..<firstSlash].lastIndex(of: 0x40) {
      let removedCount = atIdx - authorityStart + 1
      bytes.removeSubrange(authorityStart...atIdx)
      updatedFirstSlash -= removedCount
    }
    if hasNonPortColonOutsideIPv6(bytes[authorityStart..<updatedFirstSlash]),
      bytes[updatedFirstSlash...].contains(0x40)
    {
      bytes.removeSubrange(authorityStart...)
      return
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
    let firstDelimiter =
      bytes.firstIndex { isSlash($0) || isQueryOrFragment($0) } ?? bytes.endIndex
    if bytes[..<firstDelimiter].contains(0x40) {
      return 0
    }
    return nil
  }

  private static func hasNonPortColonOutsideIPv6(_ host: ArraySlice<UInt8>) -> Bool {
    let tail: ArraySlice<UInt8>
    if host.first == 0x5B, let closeIdx = host.firstIndex(of: 0x5D) {
      tail = host[host.index(after: closeIdx)...]
    } else {
      tail = host
    }
    guard let colonIdx = tail.firstIndex(of: 0x3A) else { return false }
    let afterColon = tail[tail.index(after: colonIdx)...]
    return afterColon.isEmpty || !afterColon.allSatisfy { (0x30...0x39).contains($0) }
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
