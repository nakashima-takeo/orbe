import Darwin
import Foundation

/// ドメイン／ホスト表記の厳密正規化（ポート無し・小文字・IPv6 角括弧除去・単一末尾ドット除去）、
/// ポート付きサイトホストキー正規化、および HTTP(S) URL からの正準ホスト抽出。
extension BrowserURLInput {
  /// ドメイン／ホスト表記をポート無し・小文字・IPv6 角括弧除去・単一末尾ドット（FQDN）除去へ正規化する。
  /// 不正なホスト（空・前後空白・先頭ドット・連続末尾ドット・ポート付き・括弧不整合・制御文字・URI 区切り文字・連続ドット等）は
  /// 空文字を返し、常に冪等（`normalizeDomain(normalizeDomain(x)) == normalizeDomain(x)`）を保つ。
  static func normalizeDomain(_ raw: String) -> String {
    let lower = raw.lowercased()
    let scalars = lower.unicodeScalars
    guard !scalars.isEmpty else { return "" }

    if scalars.contains("[") || scalars.contains("]") {
      guard scalars.first == "[", scalars.last == "]", scalars.count >= 2 else { return "" }
      let inner = String(scalars.dropFirst().dropLast())
      guard !inner.unicodeScalars.contains("["), !inner.unicodeScalars.contains("]"),
        let canonical = canonicalIPv6Literal(inner)
      else { return "" }
      return canonical
    }

    if scalars.contains(":") {
      return canonicalIPv6Literal(lower) ?? ""
    }

    let asciiCandidate: String
    if scalars.allSatisfy(\.isASCII) {
      asciiCandidate = lower
    } else {
      guard raw.unicodeScalars.allSatisfy(isAllowedPreIDNAScalar),
        let encoded = idnaEncodeHost(raw)
      else { return "" }
      asciiCandidate = encoded.lowercased()
    }

    var stripped = asciiCandidate.unicodeScalars[...]
    if stripped.last == "." {
      stripped.removeLast()
    }
    guard !stripped.isEmpty else { return "" }
    let value = String(stripped)
    return isValidASCIIDomainHost(value) ? value : ""
  }

  /// ポート付きサイトホストキー（`host` または `host:port`、IPv6 は `[addr]` / `[addr]:port`）を正規化する。
  /// 前後空白・先頭ドット・連続末尾ドット・範囲外ポート等の不正入力は空文字を返し、常に冪等を保つ。
  static func normalizeSiteHostKey(_ raw: String) -> String {
    guard !raw.isEmpty else { return "" }
    if raw.hasPrefix("[") {
      guard let close = raw.firstIndex(of: "]") else { return "" }
      let normalizedHost = normalizeDomain(String(raw[...close]))
      guard !normalizedHost.isEmpty else { return "" }
      let rest = raw[raw.index(after: close)...]
      if rest.isEmpty {
        return "[\(normalizedHost)]"
      }
      guard rest.hasPrefix(":"), let port = parseValidPort(rest.dropFirst()) else { return "" }
      return "[\(normalizedHost)]:\(port)"
    }
    if raw.contains("[") || raw.contains("]") {
      return ""
    }
    if let firstColon = raw.firstIndex(of: ":") {
      if raw[raw.index(after: firstColon)...].contains(":") {
        let normalizedHost = normalizeDomain(raw)
        return normalizedHost.isEmpty ? "" : "[\(normalizedHost)]"
      }
      let hostPart = String(raw[..<firstColon])
      let portPart = raw[raw.index(after: firstColon)...]
      let normalizedHost = normalizeDomain(hostPart)
      guard !normalizedHost.isEmpty, let port = parseValidPort(portPart) else { return "" }
      return "\(normalizedHost):\(port)"
    }
    return normalizeDomain(raw)
  }

  /// 非空の ASCII 数字列（`0...9` のみ）かを判定する。
  static func isASCIIDigits(_ text: Substring) -> Bool {
    !text.isEmpty && text.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
  }

  /// ASCII 数字列が有効な TCP ポート番号（`1...65535`）なら整数値を返す。
  static func parseValidPort(_ text: Substring) -> Int? {
    guard isASCIIDigits(text),
      let port = Int(text),
      (1...65535).contains(port)
    else { return nil }
    return port
  }

  /// HTTP(S) URL からポート無しの正規化ホストを抽出する。非 HTTP(S) や不正ホスト・不正ポートは `nil`。
  static func normalizedHost(for url: URL?) -> String? {
    guard let url,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = url.host
    else { return nil }
    if let portRange = components.rangeOfPort, !portRange.isEmpty {
      guard let port = components.port, (1...65535).contains(port) else {
        return nil
      }
    }
    let normalized = normalizeDomain(host)
    return normalized.isEmpty ? nil : normalized
  }

  /// 小文字化済み IPv6 リテラル（ゾーン識別子付きを含む）を検証し、RFC 5952 正準文字列へ変換する。
  private static func canonicalIPv6Literal(_ value: String) -> String? {
    let scalars = value.unicodeScalars
    guard !scalars.isEmpty, scalars.first != ".", scalars.last != ".",
      scalars.allSatisfy(\.isASCII)
    else { return nil }
    let parts = value.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
    let address = parts[0]
    guard !address.isEmpty, address.contains(":"),
      address.unicodeScalars.allSatisfy(isIPv6AddressScalar)
    else { return nil }
    var zoneSuffix = ""
    if parts.count == 2 {
      let zone = parts[1]
      let zoneScalars = zone.unicodeScalars
      guard !zoneScalars.isEmpty,
        zoneScalars.first != ".", zoneScalars.last != ".", !zone.contains(".."),
        zoneScalars.allSatisfy(isIPv6ZoneScalar)
      else { return nil }
      zoneSuffix = "%\(zone)"
    }
    var ipv6 = in6_addr()
    guard String(address).withCString({ inet_pton(AF_INET6, $0, &ipv6) }) == 1 else {
      return nil
    }
    var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
    guard inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(buffer.count)) != nil else {
      return nil
    }
    return String(cString: buffer).lowercased() + zoneSuffix
  }

  private static func isIPv6AddressScalar(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
      || scalar == ":" || scalar == "."
  }

  private static func isIPv6ZoneScalar(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9")
      || scalar == "-" || scalar == "_" || scalar == "."
  }

  private static func idnaEncodeHost(_ raw: String) -> String? {
    var components = URLComponents()
    components.scheme = "https"
    components.host = raw
    return components.encodedHost
  }

  /// 単一末尾ドット除去および IDNA 正規化済みの非 IPv6 ホスト名が厳密な ASCII ホスト文字集合へ収まるかを検証する。
  private static func isValidASCIIDomainHost(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard !scalars.isEmpty, scalars.first != ".", scalars.last != "." else { return false }
    var previousWasDot = false
    for scalar in scalars {
      guard isValidASCIIDomainScalar(scalar, allowUppercase: false) else { return false }
      if scalar == "." {
        guard !previousWasDot else { return false }
        previousWasDot = true
      } else {
        previousWasDot = false
      }
    }
    return true
  }

  private static func isAllowedPreIDNAScalar(_ scalar: Unicode.Scalar) -> Bool {
    if CharacterSet.whitespacesAndNewlines.contains(scalar)
      || scalar.properties.isWhitespace
      || scalar.properties.isDefaultIgnorableCodePoint
      || scalar.properties.isBidiControl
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
      return isValidASCIIDomainScalar(scalar, allowUppercase: true)
    }
    return true
  }

  private static func isValidASCIIDomainScalar(
    _ scalar: Unicode.Scalar, allowUppercase: Bool
  ) -> Bool {
    guard scalar.isASCII else { return false }
    if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
      return true
    }
    if allowUppercase && scalar >= "A" && scalar <= "Z" {
      return true
    }
    return scalar == "." || scalar == "-" || scalar == "_"
  }
}
