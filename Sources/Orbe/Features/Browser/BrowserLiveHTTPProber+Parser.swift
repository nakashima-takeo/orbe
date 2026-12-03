import Foundation

/// HTTP 応答ヘッダの純粋パーサ・受理判定・同一オリジン 3xx 解決。
enum BrowserLiveHTTPResponseParser {
  struct ParsedResponse: Equatable, Sendable {
    let statusCode: Int
    let contentTypeMediaType: String?
    let location: String?
  }

  enum ParseOutcome: Equatable, Sendable {
    case parsed(ParsedResponse)
    case nonHTTP
    case incomplete
  }

  static let acceptedStatuses: Set<Int> = Set(200...299).union([401, 403, 500])
  static let redirectStatuses: Set<Int> = [301, 302, 303, 307, 308]
  static let htmlMediaTypes: Set<String> = ["text/html", "application/xhtml+xml"]

  private static let httpPrefix: [UInt8] = Array("HTTP/".utf8)
  private static let headerTerminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]

  static func isAcceptedStatus(_ code: Int) -> Bool {
    acceptedStatuses.contains(code)
  }

  static func isRedirectStatus(_ code: Int) -> Bool {
    redirectStatuses.contains(code)
  }

  static func isHTMLMediaType(_ mediaType: String?) -> Bool {
    guard let mediaType else { return false }
    return htmlMediaTypes.contains(mediaType)
  }

  static func shouldFallbackToGET(afterHead response: ParsedResponse) -> Bool {
    response.statusCode == 405 || response.statusCode == 501
      || (isAcceptedStatus(response.statusCode) && response.contentTypeMediaType == nil)
  }

  static func classifyFinal(_ response: ParsedResponse) -> BrowserLiveProbeResult {
    isAcceptedStatus(response.statusCode) && isHTMLMediaType(response.contentTypeMediaType)
      ? .html(resolvedHost: nil) : .nonHTML
  }

  static func parse(_ bytes: [UInt8]) -> ParseOutcome {
    guard !bytes.isEmpty else { return .incomplete }
    let prefixCheckLen = min(bytes.count, httpPrefix.count)
    for idx in 0..<prefixCheckLen where bytes[idx] != httpPrefix[idx] {
      return .nonHTTP
    }
    guard let endIndex = indexOf(headerTerminator, in: bytes) else {
      return .incomplete
    }
    let headerBytes = bytes[0..<endIndex]
    guard
      let headerText = String(bytes: headerBytes, encoding: .utf8)
        ?? String(bytes: headerBytes, encoding: .isoLatin1)
    else { return .nonHTTP }
    let lines = headerText.components(separatedBy: "\r\n")
    guard let statusLine = lines.first, let statusCode = parseStatusCode(statusLine) else {
      return .nonHTTP
    }
    let (mediaType, location) = parseHeaders(lines.dropFirst())
    return .parsed(
      ParsedResponse(statusCode: statusCode, contentTypeMediaType: mediaType, location: location))
  }

  private static func parseHeaders(_ lines: ArraySlice<String>) -> (String?, String?) {
    var mediaType: String?
    var location: String?
    for line in lines {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = trimOWS(line[..<colon]).lowercased()
      let value = trimOWS(line[line.index(after: colon)...])
      guard !value.isEmpty else { continue }
      if name == "content-type", mediaType == nil {
        let rawType = value.split(separator: ";", maxSplits: 1).first.map(trimOWS) ?? ""
        if !rawType.isEmpty {
          mediaType = rawType.lowercased()
        }
      } else if name == "location", location == nil {
        location = value
      }
    }
    return (mediaType, location)
  }

  /// `Location` が同一オリジンの平文 HTTP であればリクエスト対象パス（`/...`）を返す。
  static func resolveSameOriginRedirect(
    location rawLocation: String,
    currentPath: String,
    displayHost: String,
    port: UInt16
  ) -> String? {
    guard !rawLocation.isEmpty, containsNoControlOrSpace(rawLocation) else { return nil }
    let withoutFragment =
      rawLocation.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
      .map(String.init) ?? ""
    guard !withoutFragment.isEmpty else { return nil }

    let resolvedTarget: String?
    if withoutFragment.hasPrefix("//") {
      resolvedTarget = resolveAbsoluteRedirect(
        "http:" + withoutFragment, displayHost: displayHost, port: port)
    } else if hasURIScheme(withoutFragment) {
      resolvedTarget = resolveAbsoluteRedirect(
        withoutFragment, displayHost: displayHost, port: port)
    } else if withoutFragment.hasPrefix("/") {
      resolvedTarget = withoutFragment
    } else if withoutFragment.hasPrefix("?") {
      let basePath =
        currentPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first
        .map(String.init) ?? "/"
      resolvedTarget = (basePath.isEmpty ? "/" : basePath) + withoutFragment
    } else {
      resolvedTarget = resolveRelativeRedirect(
        withoutFragment, currentPath: currentPath, displayHost: displayHost, port: port)
    }

    guard let target = resolvedTarget, isSafeRequestTarget(target) else { return nil }
    return target
  }

  private static func resolveAbsoluteRedirect(
    _ raw: String,
    displayHost: String,
    port: UInt16
  ) -> String? {
    guard let components = URLComponents(string: raw),
      components.scheme?.lowercased() == "http",
      components.percentEncodedUser == nil,
      components.percentEncodedPassword == nil,
      let rawHost = components.host
    else { return nil }
    let resolvedPort: Int
    if let portRange = components.rangeOfPort, !portRange.isEmpty {
      guard let explicit = components.port, (1...65535).contains(explicit) else { return nil }
      resolvedPort = explicit
    } else {
      resolvedPort = 80
    }
    guard resolvedPort == Int(port) else { return nil }
    let normalized = BrowserURLInput.normalizeDomain(rawHost)
    guard !normalized.isEmpty,
      BrowserLivePortFilter.matchesDisplayHost(normalized, displayHost: displayHost)
    else { return nil }
    let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
    if let query = components.percentEncodedQuery {
      return "\(path)?\(query)"
    }
    return path
  }

  private static func resolveRelativeRedirect(
    _ relative: String,
    currentPath: String,
    displayHost: String,
    port: UInt16
  ) -> String? {
    let basePath = currentPath.hasPrefix("/") ? currentPath : "/" + currentPath
    let authority = BrowserLivePortFilter.hostPortLabel(displayHost: displayHost, port: port)
    guard let base = URL(string: "http://\(authority)\(basePath)"),
      let absolute = URL(string: relative, relativeTo: base)?.absoluteURL
    else { return nil }
    return resolveAbsoluteRedirect(absolute.absoluteString, displayHost: displayHost, port: port)
  }

  private static func parseStatusCode(_ line: String) -> Int? {
    guard line.hasPrefix("HTTP/") else { return nil }
    guard let firstSpace = line.firstIndex(of: " ") else { return nil }
    let version = line[line.index(line.startIndex, offsetBy: 5)..<firstSpace]
    guard !version.isEmpty,
      version.unicodeScalars.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." })
    else { return nil }
    let afterSpace = line[line.index(after: firstSpace)...]
    guard afterSpace.count >= 3 else { return nil }
    let codeSlice = afterSpace.prefix(3)
    guard BrowserURLInput.isASCIIDigits(codeSlice),
      let code = Int(codeSlice),
      (100...599).contains(code)
    else { return nil }
    let remainder = afterSpace.dropFirst(3)
    guard remainder.isEmpty || remainder.first == " " else { return nil }
    return code
  }

  private static func hasURIScheme(_ text: String) -> Bool {
    guard let colon = text.firstIndex(of: ":") else { return false }
    let prefix = text[..<colon]
    guard let first = prefix.unicodeScalars.first, isASCIIAlpha(first) else { return false }
    return prefix.unicodeScalars.allSatisfy {
      isASCIIAlpha($0) || ($0 >= "0" && $0 <= "9") || $0 == "+" || $0 == "-" || $0 == "."
    }
  }

  private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
    (scalar >= "A" && scalar <= "Z") || (scalar >= "a" && scalar <= "z")
  }

  private static func containsNoControlOrSpace(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy { scalar in
      scalar.value > 0x20 && scalar.value != 0x7F && !scalar.properties.isWhitespace
    }
  }

  private static func isSafeRequestTarget(_ target: String) -> Bool {
    target.hasPrefix("/")
      && target.unicodeScalars.allSatisfy { $0.value >= 0x21 && $0.value <= 0x7E }
  }

  private static func trimOWS(_ slice: Substring) -> String {
    var result = slice
    while let first = result.first, first == " " || first == "\t" {
      result = result.dropFirst()
    }
    while let last = result.last, last == " " || last == "\t" {
      result = result.dropLast()
    }
    return String(result)
  }

  private static func indexOf(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
    guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
    let limit = haystack.count - needle.count
    for idx in 0...limit {
      var matched = true
      for offset in 0..<needle.count where haystack[idx + offset] != needle[offset] {
        matched = false
        break
      }
      if matched { return idx }
    }
    return nil
  }
}
