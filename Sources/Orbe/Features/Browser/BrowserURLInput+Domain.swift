import Darwin
import Foundation

/// ドメイン／ホスト表記の厳密正規化（ポート無し・小文字・IPv6 角括弧除去・先頭および末尾ドット除去）と
/// HTTP(S) URL からの正準ホスト抽出。
extension BrowserURLInput {
  /// ドメイン／ホスト表記をポート無し・小文字・IPv6 角括弧除去・先頭および末尾ドット除去へ正規化する。
  /// 不正なホスト（空・ポート付き・括弧不整合・空白や制御文字・URI 区切り文字・連続ドット等）は空文字を返し、
  /// 常に冪等（`normalizeDomain(normalizeDomain(x)) == normalizeDomain(x)`）を保つ。
  static func normalizeDomain(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let scalars = trimmed.unicodeScalars
    guard !scalars.isEmpty else { return "" }

    if scalars.contains("[") || scalars.contains("]") {
      guard scalars.first == "[", scalars.last == "]", scalars.count >= 2 else { return "" }
      let inner = String(scalars.dropFirst().dropLast())
      guard !inner.unicodeScalars.contains("["), !inner.unicodeScalars.contains("]"),
        isValidIPv6Literal(inner)
      else { return "" }
      return inner
    }

    if scalars.contains(":") {
      return isValidIPv6Literal(trimmed) ? trimmed : ""
    }

    var stripped = scalars[...]
    while stripped.first == "." { stripped.removeFirst() }
    while stripped.last == "." { stripped.removeLast() }
    guard !stripped.isEmpty else { return "" }
    let value = String(stripped)
    return isValidDomainHost(value) ? value : ""
  }

  /// HTTP(S) URL からポート無しの正規化ホストを抽出する。非 HTTP(S) や不正ホスト・不正ポートは `nil`。
  static func normalizedHost(for url: URL?) -> String? {
    guard let url,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = url.host
    else { return nil }
    if let port = url.port, !(1...65535).contains(port) {
      return nil
    }
    let normalized = normalizeDomain(host)
    return normalized.isEmpty ? nil : normalized
  }

  /// 小文字化済み文字列が正当な IPv6 リテラル（RFC 6874 のゾーン識別子付きを含む）かを検証する。
  private static func isValidIPv6Literal(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard !scalars.isEmpty, scalars.first != ".", scalars.last != ".",
      scalars.allSatisfy(\.isASCII)
    else { return false }
    let parts = value.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
    let address = parts[0]
    guard !address.isEmpty, address.contains(":"),
      address.unicodeScalars.allSatisfy(isIPv6AddressScalar)
    else { return false }
    if parts.count == 2 {
      let zone = parts[1]
      let zoneScalars = zone.unicodeScalars
      guard !zoneScalars.isEmpty,
        zoneScalars.first != ".", zoneScalars.last != ".", !zone.contains(".."),
        zoneScalars.allSatisfy(isIPv6ZoneScalar)
      else { return false }
    }
    var ipv6 = in6_addr()
    return String(address).withCString { inet_pton(AF_INET6, $0, &ipv6) } == 1
  }

  private static func isIPv6AddressScalar(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
      || scalar == ":" || scalar == "."
  }

  private static func isIPv6ZoneScalar(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
      || scalar == "-" || scalar == "_" || scalar == "."
  }

  /// 先頭・末尾ドット除去および小文字化済みの非 IPv6 ホスト名が有効（ASCII/IDN/IPv4）かを検証する。
  private static func isValidDomainHost(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard !scalars.isEmpty, scalars.first != ".", scalars.last != "." else { return false }
    var previousWasDot = false
    for scalar in scalars {
      guard isValidDomainScalar(scalar) else { return false }
      if scalar == "." {
        guard !previousWasDot else { return false }
        previousWasDot = true
      } else {
        previousWasDot = false
      }
    }
    return true
  }

  private static func isValidDomainScalar(_ scalar: Unicode.Scalar) -> Bool {
    if CharacterSet.whitespacesAndNewlines.contains(scalar)
      || scalar.properties.isWhitespace
      || scalar.properties.isDefaultIgnorableCodePoint
    {
      return false
    }
    switch scalar.properties.generalCategory {
    case .control, .format, .privateUse, .surrogate, .unassigned,
      .spaceSeparator, .lineSeparator, .paragraphSeparator:
      return false
    default:
      break
    }
    if scalar.isASCII {
      return (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
        || scalar == "." || scalar == "-" || scalar == "_"
    }
    return true
  }
}
