import Foundation
import UniformTypeIdentifiers

struct UntrustedLink {
  enum BlockReason: Equatable {
    case malformed
    case unsafeCharacters
    case invalidWeb
    case remoteFile
    case inaccessibleFile
    case unsafeFile
  }

  enum Target: Equatable {
    case url(URL)
    case text(URL, lines: LineTarget? = nil)
    case typed(URL, UTType)
    case folder(URL)
  }

  enum Decision: Equatable {
    case allow(Target)
    case confirm(URL)
    case block(BlockReason)
  }

  private enum Form {
    case url
    case localPath
  }

  let raw: String
  private let form: Form
  let localHosts: Set<String>
  let allowsFileLineFragment: Bool
  let allowsSchemelessPath: Bool
  let opensHTMLInBrowser: Bool

  init(
    _ raw: String,
    localHosts: Set<String> = Self.machineHostNames(),
    allowsFileLineFragment: Bool = false,
    allowsSchemelessPath: Bool = false,
    opensHTMLInBrowser: Bool = false
  ) {
    self.raw = raw
    form = .url
    self.localHosts = Set(localHosts.map { $0.lowercased() }).union(["", "localhost"])
    self.allowsFileLineFragment = allowsFileLineFragment
    self.allowsSchemelessPath = allowsSchemelessPath
    self.opensHTMLInBrowser = opensHTMLInBrowser
  }

  init(localPath: String) {
    raw = localPath
    form = .localPath
    localHosts = []
    allowsFileLineFragment = false
    allowsSchemelessPath = false
    opensHTMLInBrowser = false
  }

  static func machineHostNames() -> Set<String> {
    var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
    guard gethostname(&buffer, buffer.count) == 0 else { return [] }
    return [String(cString: buffer)]
  }

  var decision: Decision {
    guard form == .url else { return localPathDecision }
    switch parsed {
    case .blocked(let reason): return .block(reason)
    case .url(let url, let scheme):
      if let web = Self.webDecision(url, scheme: scheme) { return web }
      return scheme == "file" ? fileDecision(url) : .confirm(url)
    }
  }

  var webURL: URL? {
    guard case .url(let url, let scheme) = parsed,
      case .allow(.url(let allowed)) = Self.webDecision(url, scheme: scheme)
    else { return nil }
    return allowed
  }

  private enum Parsed {
    case url(URL, scheme: String)
    case blocked(BlockReason)
  }

  private var parsed: Parsed {
    guard !raw.isEmpty else { return .blocked(.malformed) }

    guard !raw.unicodeScalars.contains(where: Self.isUnsafeCharacter) else {
      return .blocked(.unsafeCharacters)
    }

    let url = Self.parseURL(raw)
    if let url, let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
      return .url(url, scheme: scheme)
    }
    guard allowsSchemelessPath else { return .blocked(.malformed) }
    let path = NSString(string: raw).expandingTildeInPath
    guard path.hasPrefix("/") else { return .blocked(url == nil ? .malformed : .inaccessibleFile) }
    return .url(URL(fileURLWithPath: path), scheme: "file")
  }

  private static func webDecision(_ url: URL, scheme: String) -> Decision? {
    switch scheme {
    case "http", "https":
      guard let host = url.host, !host.isEmpty else { return .block(.invalidWeb) }
      return .allow(.url(url))

    case "mailto":
      guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        !components.path.isEmpty
      else {
        return .block(.malformed)
      }
      return .allow(.url(url))

    default:
      return nil
    }
  }

  func displayString(for decision: Decision) -> String {
    if case .confirm(let url) = decision, url.isFileURL { return Self.visualized(url.path) }
    return visibleString
  }

  var visibleString: String { Self.visualized(raw) }

  var copyString: String {
    guard let url = Self.parseURL(raw), url.isFileURL,
      case .valid = Self.decodeFileURLPath(url, allowsTrailingEncodedTab: true)
    else { return visibleString }
    return Self.visualized((Self.canonicalFileURL(url) ?? url.standardizedFileURL).path)
  }

  static func escapeUnsafe(_ scalar: Unicode.Scalar) -> String {
    String(format: "\\u{%04X}", scalar.value)
  }

  private static func visualized(_ text: String) -> String {
    var result = ""
    result.unicodeScalars.reserveCapacity(text.unicodeScalars.count)
    for scalar in text.unicodeScalars {
      if isUnsafeCharacter(scalar) {
        result += escapeUnsafe(scalar)
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }

  private var localPathDecision: Decision {
    guard raw.hasPrefix("/") else { return .block(.malformed) }
    guard !raw.unicodeScalars.contains(where: Self.isUnsafeCharacter) else {
      return .block(.unsafeCharacters)
    }
    return Self.entityDecision(URL(fileURLWithPath: raw), opensHTML: false)
  }

  private func fileDecision(_ url: URL) -> Decision {
    guard url.isFileURL else { return .block(.malformed) }
    switch Self.decodeFileURLPath(url, allowsTrailingEncodedTab: true) {
    case .valid: break
    case .unsafeCharacters: return .block(.unsafeCharacters)
    case .malformed: return .block(.malformed)
    }
    guard url.query(percentEncoded: true) == nil else { return .block(.malformed) }
    let fragment = url.fragment(percentEncoded: true)
    let lines = allowsFileLineFragment ? fragment.flatMap(LineTarget.parse) : nil
    guard fragment == nil || lines != nil || opensHTMLInBrowser else { return .block(.malformed) }
    guard localHosts.contains((url.host ?? "").lowercased()) else { return .block(.remoteFile) }
    let family = Self.entityDecision(url, opensHTML: opensHTMLInBrowser)
    guard fragment != nil, family != .block(.inaccessibleFile) else { return family }
    if case .allow(.typed(_, .html)) = family { return family }
    guard let lines, case .allow(.text(let targetURL, _)) = family else {
      return .block(.malformed)
    }
    return .allow(.text(targetURL, lines: lines))
  }

  private static func entityDecision(_ url: URL, opensHTML: Bool) -> Decision {
    guard let canonical = canonicalFileURL(url) else { return .block(.inaccessibleFile) }
    let values: URLResourceValues
    do {
      values = try canonical.resourceValues(forKeys: [
        .contentTypeKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey,
      ])
    } catch {
      return .block(.inaccessibleFile)
    }
    let isDirectory = values.isDirectory == true
    guard isDirectory || values.isRegularFile == true else { return .block(.inaccessibleFile) }
    let family = familyDecision(
      canonical, type: values.contentType ?? .data, isDirectory: isDirectory,
      isPackage: values.isPackage == true, opensHTML: opensHTML)
    if case .allow = family, mayOpenAsWorkspace(canonical) { return .confirm(canonical) }
    return family
  }

  private static func familyDecision(
    _ canonical: URL, type: UTType, isDirectory: Bool, isPackage: Bool, opensHTML: Bool
  ) -> Decision {
    if forwardingTypes.contains(where: type.conforms(to:)) { return .block(.unsafeFile) }
    if isDirectory {
      if executableTypes.contains(where: type.conforms(to:)) { return .block(.unsafeFile) }
      return isPackage ? .confirm(canonical) : .allow(.folder(canonical))
    }
    if visualTypes.contains(where: type.conforms(to:)) { return .allow(.typed(canonical, type)) }
    if opensHTML, type.conforms(to: .html), let head = leadingBytes(canonical), !head.contains(0) {
      return .allow(.typed(canonical, .html))
    }
    if type.conforms(to: .text) { return .allow(.text(canonical)) }
    if contentDecidedTypes.contains(where: type.conforms(to:)) || hasNoDeclaredType(type),
      looksLikeText(canonical)
    {
      return .allow(.text(canonical))
    }
    if type.conforms(to: .audiovisualContent) { return .allow(.typed(canonical, type)) }
    if executableTypes.contains(where: type.conforms(to:)) { return .block(.unsafeFile) }
    return .confirm(canonical)
  }

  private static func canonicalFileURL(_ url: URL) -> URL? {
    guard let resolved = realpath(url.standardizedFileURL.path, nil) else { return nil }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved))
  }

  private static let forwardingTypes: [UTType] =
    [.internetLocation, UTType("public.stored-url"), .aliasFile].compactMap { $0 }

  private static func mayOpenAsWorkspace(_ url: URL) -> Bool {
    let path = url.path.lowercased().utf8
    let suffix = ".code-workspace".utf8
    return path.last == UInt8(ascii: " ") || path.last == UInt8(ascii: "\t")
      || path.suffix(suffix.count).elementsEqual(suffix)
  }

  private static let executableTypes: [UTType] = [.application, .executable]

  private static let contentDecidedTypes: [UTType] = [.executable, .audiovisualContent]

  private static let visualTypes: [UTType] = [.image, .pdf]

  private static func hasNoDeclaredType(_ type: UTType) -> Bool {
    type.isDynamic || type == .data
  }

  private static let sniffLength = 8 * 1024

  private static func leadingBytes(_ url: URL) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    return try? handle.read(upToCount: sniffLength) ?? Data()
  }

  private static func looksLikeText(_ url: URL) -> Bool {
    guard let data = leadingBytes(url), !data.contains(0) else { return false }
    if data.count < sniffLength { return String(data: data, encoding: .utf8) != nil }
    return (0...3).contains { String(data: data.dropLast($0), encoding: .utf8) != nil }
  }

  static func isUnsafeCharacter(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == " " { return false }
    let properties = scalar.properties
    if properties.isDefaultIgnorableCodePoint { return true }
    switch properties.generalCategory {
    case .control, .format, .privateUse, .surrogate, .unassigned,
      .spaceSeparator, .lineSeparator, .paragraphSeparator:
      return true
    default:
      return false
    }
  }
}

extension UntrustedLink {
  enum LineTarget: Equatable, Sendable {
    case line(Int)
    case range(ClosedRange<Int>)

    static func parse(_ fragment: String) -> LineTarget? {
      guard fragment.hasPrefix("L") else { return nil }
      let rest = fragment.dropFirst()
      if let dash = rest.firstIndex(of: "-") {
        let startPart = rest[..<dash]
        let afterDash = rest[rest.index(after: dash)...]
        guard afterDash.hasPrefix("L") else { return nil }
        let endPart = afterDash.dropFirst()
        guard let start = positiveLineNumber(startPart),
          let end = positiveLineNumber(endPart),
          start <= end
        else { return nil }
        return .range(start...end)
      }
      guard let line = positiveLineNumber(rest) else { return nil }
      return .line(line)
    }

    var fragment: String {
      switch self {
      case .line(let line): "L\(line)"
      case .range(let range): "L\(range.lowerBound)-L\(range.upperBound)"
      }
    }

    static func positiveLineNumber(_ part: Substring) -> Int? {
      guard !part.isEmpty, let first = part.unicodeScalars.first, first >= "1", first <= "9",
        part.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" })
      else { return nil }
      return Int(part)
    }
  }
}
