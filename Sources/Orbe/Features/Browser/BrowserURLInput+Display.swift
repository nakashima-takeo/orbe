import Foundation

/// URL 表示分解・危険文字再エンコード・長大 URL の表示／編集上限防御。
extension BrowserURLInput {
  static let maxDisplayPathLength = 2_048
  static let maxEditingURLLength = 32_768

  /// URL 欄編集開始時の初期文字列を上限へ収める（超過時は未変更確定での原 URL 復元へ使う）。
  static func cappedEditingText(
    _ raw: String, limit: Int = maxEditingURLLength
  ) -> (text: String, wasTruncated: Bool) {
    guard limit > 0 else { return ("", !raw.isEmpty) }
    guard let cut = raw.index(raw.startIndex, offsetBy: limit, limitedBy: raw.endIndex),
      cut < raw.endIndex
    else { return (raw, false) }
    return (String(raw[..<cut]), true)
  }

  /// URL をホスト部とパス部へ分解する。`about:blank` 等の空ページは `nil`。
  static func display(_ url: URL?, isSecure: Bool? = nil) -> BrowserDisplayURL? {
    guard let url else { return nil }
    let scheme = url.scheme?.lowercased()
    if scheme == "about" { return nil }
    let resolvedSecure = isSecure ?? (scheme == "https")
    let raw = strippingCredentials(url).absoluteString
    guard let rawHost = url.host, !rawHost.isEmpty else {
      guard !raw.isEmpty else { return nil }
      return BrowserDisplayURL(
        host: sanitizeDisplayBounded(raw, outputLimit: maxDisplayPathLength),
        path: "", isSecure: resolvedSecure, raw: raw)
    }
    let host = normalizedHost(for: url) ?? rawHost
    let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let formattedHost = sanitizeDisplayBounded(
      url.port.map { "\(displayHost):\($0)" } ?? displayHost, outputLimit: maxDisplayPathLength)
    return BrowserDisplayURL(
      host: formattedHost, path: formattedDisplayPath(for: url),
      isSecure: resolvedSecure, raw: raw)
  }

  /// URL 表示の並び替えや切り詰めを引き起こす Bidi 書式文字・制御文字・行/段落区切りのみを
  /// UTF-8 バイト単位で再パーセントエンコードし、日本語等の可読パスは維持する。
  static func sanitizeForDisplay(_ text: String) -> String {
    guard text.unicodeScalars.contains(where: requiresDisplayPercentEncoding) else { return text }
    var result = ""
    result.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
      if requiresDisplayPercentEncoding(scalar) {
        appendPercentEncoded(scalar, into: &result)
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  private struct BoundedDisplayBuffer {
    let outputLimit: Int
    let scanLimit: Int
    var text = ""
    var outputCount = 0
    var scannedCount = 0

    var hasCapacity: Bool { outputCount < outputLimit && scannedCount < scanLimit }

    init(outputLimit: Int) {
      self.outputLimit = outputLimit
      self.scanLimit = outputLimit * 4
    }

    mutating func appendLiteral(_ character: Character) {
      guard hasCapacity else { return }
      text.append(character)
      outputCount += 1
      scannedCount += 1
    }

    mutating func appendSanitized(_ segment: String) {
      for scalar in segment.unicodeScalars {
        guard hasCapacity else { break }
        scannedCount += 1
        if BrowserURLInput.requiresDisplayPercentEncoding(scalar) {
          let encodedWidth = scalar.utf8.count * 3
          guard outputCount + encodedWidth <= outputLimit else {
            outputCount = outputLimit
            return
          }
          BrowserURLInput.appendPercentEncoded(scalar, into: &text)
          outputCount += encodedWidth
        } else {
          text.unicodeScalars.append(scalar)
          outputCount += 1
        }
      }
    }
  }

  private static func formattedDisplayPath(for url: URL) -> String {
    var buffer = BoundedDisplayBuffer(outputLimit: maxDisplayPathLength)
    let path = url.path
    if path != "/", !path.isEmpty {
      buffer.appendSanitized(path)
    }
    if buffer.hasCapacity, let query = url.query, !query.isEmpty {
      buffer.appendLiteral("?")
      buffer.appendSanitized(query)
    }
    if buffer.hasCapacity, let fragment = url.fragment, !fragment.isEmpty {
      buffer.appendLiteral("#")
      buffer.appendSanitized(fragment)
    }
    return buffer.text
  }

  private static func sanitizeDisplayBounded(_ text: String, outputLimit: Int) -> String {
    var buffer = BoundedDisplayBuffer(outputLimit: outputLimit)
    buffer.appendSanitized(text)
    return buffer.text
  }

  private static func appendPercentEncoded(_ scalar: Unicode.Scalar, into result: inout String) {
    for byte in scalar.utf8 {
      result.append("%")
      result.append(hexDigits[Int(byte >> 4)])
      result.append(hexDigits[Int(byte & 0x0F)])
    }
  }

  private static func requiresDisplayPercentEncoding(_ scalar: Unicode.Scalar) -> Bool {
    let properties = scalar.properties
    if properties.isBidiControl { return true }
    switch properties.generalCategory {
    case .control, .lineSeparator, .paragraphSeparator:
      return true
    default:
      return false
    }
  }

  private static let hexDigits: [Character] = Array("0123456789ABCDEF")
}
