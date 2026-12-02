import Foundation

/// ツールバー URL 欄・新タブ入力欄からの入力解決結果。
enum BrowserInputResolution: Equatable, Sendable {
  case navigate(URL)
  case search(URL, query: String)
  case rejected
}

/// ツールバーの URL 欄に表示する分解済み URL。ホスト部とパス部を 2 トーンで描き分ける。
struct BrowserDisplayURL: Equatable {
  let host: String
  let path: String
  let isSecure: Bool
  let raw: String
}

/// URL 欄の表示分解と入力正規化（純粋関数）。
enum BrowserURLInput {
  /// HTTP(S) スキームかつ有効なホスト・ポートを持つナビゲーション可能な URL かを判定する。
  static func isValidHTTPNavigationURL(_ url: URL?) -> Bool {
    normalizedHost(for: url) != nil
  }

  /// URL から認証情報（`user` / `password`）を除去する。認証情報を持たない場合は元 URL を無変更で返す。
  static func strippingCredentials(_ url: URL) -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
      components.percentEncodedUser != nil || components.percentEncodedPassword != nil
    else { return url }
    components.percentEncodedUser = nil
    components.percentEncodedPassword = nil
    return components.url ?? url
  }

  /// URL をホスト部とパス部へ分解する。`about:blank` 等の空ページは `nil`。
  static func display(_ url: URL?, isSecure: Bool? = nil) -> BrowserDisplayURL? {
    guard let url else { return nil }
    let scheme = url.scheme?.lowercased()
    if scheme == "about" { return nil }
    let resolvedSecure = isSecure ?? (scheme == "https")
    let raw = strippingCredentials(url).absoluteString
    guard let host = url.host, !host.isEmpty else {
      guard !raw.isEmpty else { return nil }
      return BrowserDisplayURL(
        host: sanitizeForDisplay(raw), path: "", isSecure: resolvedSecure, raw: raw)
    }
    let displayHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    let formattedHost = sanitizeForDisplay(url.port.map { "\(displayHost):\($0)" } ?? displayHost)
    var suffix = url.path == "/" ? "" : sanitizeForDisplay(url.path)
    if let query = url.query, !query.isEmpty {
      suffix += "?\(sanitizeForDisplay(query))"
    }
    if let fragment = url.fragment, !fragment.isEmpty {
      suffix += "#\(sanitizeForDisplay(fragment))"
    }
    return BrowserDisplayURL(
      host: formattedHost, path: suffix, isSecure: resolvedSecure, raw: raw)
  }

  /// URL 表示の並び替えや切り詰めを引き起こす Bidi 書式文字・制御文字・行/段落区切りのみを
  /// UTF-8 バイト単位で再パーセントエンコードし、日本語等の可読パスは維持する。
  static func sanitizeForDisplay(_ text: String) -> String {
    guard text.unicodeScalars.contains(where: requiresDisplayPercentEncoding) else { return text }
    var result = ""
    result.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
      if requiresDisplayPercentEncoding(scalar) {
        for byte in scalar.utf8 {
          result.append("%")
          result.append(hexDigits[Int(byte >> 4)])
          result.append(hexDigits[Int(byte & 0x0F)])
        }
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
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

  /// 利用者が入力した文字列を HTTP(S) URL 遷移・Google 検索・拒否のいずれかへ解決する。
  /// 非 HTTP(S) の明示スキームや危険・予約スキーム接頭辞は検索へ流さず `.rejected` として遮断する。
  static func resolveInput(_ raw: String) -> BrowserInputResolution {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .rejected }

    if let schemePrefix = explicitAuthorityScheme(in: trimmed) {
      guard schemePrefix == "http" || schemePrefix == "https",
        trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
        let url = validatedHTTPURL(from: trimmed)
      else { return .rejected }
      return .navigate(url)
    }

    let lower = trimmed.lowercased()
    if blockedColonSchemePrefixes.contains(where: { lower.hasPrefix($0) }) {
      return .rejected
    }
    let hasWhitespace = trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
    if !hasWhitespace {
      switch resolveSchemeless(trimmed) {
      case .navigate(let url):
        return .navigate(url)
      case .rejected:
        return .rejected
      case .search:
        break
      }
    }
    guard let search = searchURL(for: trimmed) else { return .rejected }
    return .search(search, query: trimmed)
  }

  /// Google 検索 URL を組み立てる。クエリ値内の `+` / `&` / `=` / `#` 等も安全にパーセントエンコードする。
  static func searchURL(for query: String) -> URL? {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: searchQueryValueAllowed)
    else { return nil }
    var components = URLComponents()
    components.scheme = "https"
    components.host = "www.google.com"
    components.path = "/search"
    components.percentEncodedQuery = "q=\(encoded)"
    return components.url
  }

  /// コピー用に認証情報および追跡パラメータを除去した URL を返す。双方とも除去対象がなければ元 URL を無変更で返す。
  static func cleanURLForCopy(_ url: URL) -> URL {
    let stripped = strippingCredentials(url)
    guard var components = URLComponents(url: stripped, resolvingAgainstBaseURL: false),
      let rawQuery = components.percentEncodedQuery, !rawQuery.isEmpty
    else { return stripped }
    let segments = rawQuery.split(separator: "&", omittingEmptySubsequences: false)
    var kept: [Substring] = []
    var removedAny = false
    for segment in segments {
      let rawName = segment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)[0]
      let decodedName = (String(rawName).removingPercentEncoding ?? String(rawName)).lowercased()
      if isTrackingQueryParameter(decodedName) {
        removedAny = true
      } else {
        kept.append(segment)
      }
    }
    guard removedAny else { return stripped }
    components.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
    return components.url ?? stripped
  }

  /// 表示・表示倍率保存用のポート付き正規化ホストキー（HTTP(S) のみ）。
  /// 既定ポート（http=80, https=443）は省略し、IPv6 リテラルは角括弧付きへ正規化する。
  static func siteHostKey(for url: URL?) -> String? {
    guard let url,
      let host = normalizedHost(for: url),
      let scheme = url.scheme?.lowercased()
    else { return nil }
    let formattedHost = host.contains(":") ? "[\(host)]" : host
    let defaultPort = scheme == "https" ? 443 : 80
    if let port = url.port, port != defaultPort {
      return "\(formattedHost):\(port)"
    }
    return formattedHost
  }

  private static let blockedColonSchemePrefixes: [String] = [
    "javascript:", "data:", "file:", "vbscript:", "blob:", "about:",
    "mailto:", "tel:", "view-source:", "chrome:", "safari:", "webkit:",
  ]

  private static let trackingQueryPrefixes: [String] = [
    "utm_", "mc_", "hsa_", "oly_", "pk_", "mtm_",
  ]

  private static let trackingQueryNames: Set<String> = [
    "fbclid", "gclid", "gbraid", "wbraid", "dclid", "msclkid",
    "twclid", "ttclid", "li_fat_id", "yclid", "igshid", "igsh",
    "si", "spm", "ref_src", "ref_url", "_hsenc", "_hsmi",
    "mkt_tok", "vero_id", "wickedid", "s_cid",
    "srsltid", "gad_source", "gad_campaignid",
  ]

  private static let searchQueryValueAllowed: CharacterSet = {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "+&=#%")
    return allowed
  }()

  private static func isTrackingQueryParameter(_ lowerName: String) -> Bool {
    if trackingQueryNames.contains(lowerName) { return true }
    return trackingQueryPrefixes.contains { lowerName.hasPrefix($0) }
  }

  private static func explicitAuthorityScheme(in input: String) -> String? {
    guard let range = input.range(of: "://") else { return nil }
    let prefix = input[..<range.lowerBound]
    guard isSchemeSyntax(prefix) else { return nil }
    return prefix.lowercased()
  }

  private enum SchemelessResolution {
    case navigate(URL)
    case search
    case rejected
  }

  /// スキーム省略時の authority を 1 パスで分解し、HTTP(S) 補完遷移・検索・拒否へ分類する。
  private static func resolveSchemeless(_ input: String) -> SchemelessResolution {
    let authority = authorityPrefix(of: input)
    guard !authority.isEmpty else { return .search }

    if authority.contains("@") {
      if let colon = authority.firstIndex(of: ":"), isSchemeSyntax(authority[..<colon]) {
        return .rejected
      }
      return .search
    }

    if authority.hasPrefix("[") {
      return resolveBracketedSchemeless(input, authority: authority)
    }

    if let colon = authority.firstIndex(of: ":") {
      let host = authority[..<colon]
      let portPart = authority[authority.index(after: colon)...]
      if isASCIIDigits(portPart) {
        guard isEligibleSchemelessHost(host, hasExplicitPort: true) else { return .search }
        guard parseValidPort(portPart) != nil else { return .rejected }
        return navigateWithScheme("http", input: input)
      }
      return isSchemeSyntax(host) ? .rejected : .search
    }

    guard isEligibleSchemelessHost(authority, hasExplicitPort: false) else { return .search }
    let lowerHost = authority.lowercased()
    if isLocalOrIPv4Host(lowerHost) {
      return navigateWithScheme("http", input: input)
    }
    return navigateWithScheme("https", input: input)
  }

  private static func resolveBracketedSchemeless(
    _ input: String, authority: Substring
  ) -> SchemelessResolution {
    guard let close = authority.firstIndex(of: "]") else { return .search }
    let rest = authority[authority.index(after: close)...]
    if !rest.isEmpty {
      guard rest.hasPrefix(":") else { return .search }
      let portPart = rest.dropFirst()
      if parseValidPort(portPart) == nil {
        let isValidHost = !normalizeDomain(String(authority[...close])).isEmpty
        return isASCIIDigits(portPart) && isValidHost ? .rejected : .search
      }
    }
    return navigateWithScheme("http", input: input)
  }

  private static func navigateWithScheme(_ scheme: String, input: String) -> SchemelessResolution {
    guard let url = validatedHTTPURL(from: "\(scheme)://\(input)") else { return .search }
    return .navigate(url)
  }

  private static func validatedHTTPURL(from string: String) -> URL? {
    guard let components = URLComponents(string: string),
      let url = components.url,
      isValidHTTPNavigationURL(url)
    else { return nil }
    return url
  }

  private static func isEligibleSchemelessHost(_ host: Substring, hasExplicitPort: Bool) -> Bool {
    guard !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("..") else {
      return false
    }
    if !host.contains(".") {
      if hasExplicitPort {
        guard isASCIIHostWithLetter(host) else { return false }
      } else {
        guard host.lowercased() == "localhost" else { return false }
      }
    }
    return !normalizeDomain(String(host)).isEmpty
  }

  private static func isASCIIHostWithLetter(_ text: Substring) -> Bool {
    var hasLetter = false
    for scalar in text.unicodeScalars {
      guard scalar.isASCII else { return false }
      if (scalar >= "a" && scalar <= "z") || (scalar >= "A" && scalar <= "Z") {
        hasLetter = true
      }
    }
    return hasLetter
  }

  private static func isLocalOrIPv4Host(_ lowerHost: String) -> Bool {
    lowerHost == "localhost" || lowerHost == "127.0.0.1"
      || lowerHost.hasSuffix(".local") || isIPv4(lowerHost)
  }

  private static func authorityPrefix(of input: String) -> Substring {
    let stop = input.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? input.endIndex
    return input[..<stop]
  }

  private static func isSchemeSyntax(_ text: Substring) -> Bool {
    guard let first = text.first, first.isASCII, first.isLetter else { return false }
    return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
  }

  private static func isIPv4(_ host: String) -> Bool {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    return parts.allSatisfy { part in
      isASCIIDigits(part) && (0...255).contains(Int(part) ?? -1)
    }
  }
}
