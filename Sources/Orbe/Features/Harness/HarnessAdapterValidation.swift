import CryptoKit
import Darwin
import Foundation

/// HTTPS 限定・非空ホスト・資格情報なし・制御文字/空白なしの URL 検証。
enum HarnessAdapterURLPolicy {
  static func validateHTTPS(_ url: URL) throws -> URL {
    let raw = url.absoluteString
    guard !raw.isEmpty, !containsDisallowedURLScalar(raw) else {
      throw HarnessAdapterError.insecureURL(redactForError(raw))
    }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
      components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty,
      url.user == nil, url.password == nil,
      components.user == nil, components.password == nil,
      components.percentEncodedUser == nil, components.percentEncodedPassword == nil
    else {
      throw HarnessAdapterError.insecureURL(redactForError(raw))
    }
    return url
  }

  static func validateHTTPSString(_ raw: String) throws -> URL {
    guard !raw.isEmpty, !containsDisallowedURLScalar(raw),
      let url = URL(string: raw, encodingInvalidCharacters: false)
    else {
      throw HarnessAdapterError.insecureURL(redactForError(raw))
    }
    return try validateHTTPS(url)
  }

  static func optionalHTTPS(_ raw: String?) -> URL? {
    guard let raw else { return nil }
    return try? validateHTTPSString(raw)
  }

  /// エラー表示用に URL の資格情報・クエリ・フラグメントを UTF-8 生バイト探索で剥離して無害化する。
  static func redactForError(
    _ raw: String,
    limit: Int = HarnessTextSanitizer.defaultTitleLimit
  ) -> String {
    var bytes = Array(raw.utf8)
    if let authorityStart = firstAuthorityStartIndex(in: bytes) {
      let authorityEnd = bytes[authorityStart...].firstIndex(of: 0x2F) ?? bytes.count
      if let atIdx = bytes[authorityStart..<authorityEnd].lastIndex(of: 0x40) {
        bytes.removeSubrange(authorityStart...atIdx)
      }
    }
    if let cutIdx = bytes.firstIndex(where: { $0 == 0x3F || $0 == 0x23 }) {
      bytes.removeSubrange(cutIdx...)
    }
    let redacted = String(bytes: bytes, encoding: .utf8) ?? ""
    return HarnessTextSanitizer.sanitizeTitle(redacted, limit: limit)
  }

  static func validateArchiveURL(_ raw: String) throws -> (url: URL, format: HarnessArchiveFormat) {
    let url = try validateHTTPSString(raw)
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
      throw HarnessAdapterError.insecureURL(redactForError(raw))
    }
    let pathBytes = Array(components.percentEncodedPath.utf8)
    guard pathBytes.last != 0x2F else {
      throw HarnessAdapterError.invalidRegistryFormat(
        "archive URL の末尾にスラッシュを含めることはできません: \(redactForError(raw))")
    }
    let segmentStart = pathBytes.lastIndex(of: 0x2F).map { $0 + 1 } ?? 0
    let lowerSegment = pathBytes[segmentStart...].map { byte -> UInt8 in
      (0x41...0x5A).contains(byte) ? (byte + 0x20) : byte
    }
    if lowerSegment.count > 7, lowerSegment.suffix(7).elementsEqual(".tar.gz".utf8) {
      return (url, .tarGz)
    }
    if lowerSegment.count > 4, lowerSegment.suffix(4).elementsEqual(".zip".utf8) {
      return (url, .zip)
    }
    throw HarnessAdapterError.invalidRegistryFormat(
      "archive は .zip または .tar.gz 形式である必要があります: \(redactForError(raw))")
  }

  private static func firstAuthorityStartIndex(in bytes: [UInt8]) -> Int? {
    if let firstNonSpace = bytes.firstIndex(where: { $0 > 0x20 }),
      firstNonSpace + 1 < bytes.count,
      bytes[firstNonSpace] == 0x2F,
      bytes[firstNonSpace + 1] == 0x2F
    {
      return firstNonSpace + 2
    }
    guard bytes.count >= 3 else { return nil }
    for idx in 0...(bytes.count - 3)
    where bytes[idx] == 0x3A && bytes[idx + 1] == 0x2F && bytes[idx + 2] == 0x2F {
      return idx + 3
    }
    return nil
  }

  private static func containsDisallowedURLScalar(_ raw: String) -> Bool {
    raw.unicodeScalars.contains { scalar in
      scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
        || CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
  }
}

/// SHA-256 正規化と 64 KiB ストリーミング検証。
enum HarnessAdapterIntegrity {
  private static let chunkSize = 64 * 1024

  static func normalizeSHA256(_ raw: String) throws -> String {
    guard raw.utf8.count == 64,
      raw.unicodeScalars.allSatisfy(isASCIIHexDigit)
    else {
      throw HarnessAdapterError.invalidChecksum(HarnessTextSanitizer.sanitizeTitle(raw))
    }
    return raw.lowercased()
  }

  static func sha256Hex(ofFileAt url: URL) throws -> String {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "チェックサム計算用にファイルを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(fd) }

    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
      throw HarnessAdapterError.ioFailure("チェックサム対象が通常ファイルではありません")
    }

    var hasher = SHA256()
    var buffer = [UInt8](repeating: 0, count: chunkSize)
    while true {
      try Task.checkCancellation()
      let readCount = Darwin.read(fd, &buffer, buffer.count)
      if readCount > 0 {
        hasher.update(data: buffer[0..<readCount])
        continue
      }
      if readCount == 0 { break }
      if errno == EINTR { continue }
      throw HarnessAdapterError.ioFailure(
        "チェックサム計算中の読込に失敗しました（\(String(cString: strerror(errno)))）")
    }

    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  static func verifySHA256(ofFileAt url: URL, expected: String) throws {
    let normalized = try normalizeSHA256(expected)
    let actual = try sha256Hex(ofFileAt: url)
    guard actual == normalized else {
      throw HarnessAdapterError.checksumMismatch(expected: normalized, actual: actual)
    }
  }

  private static func isASCIIHexDigit(_ scalar: UnicodeScalar) -> Bool {
    (0x30...0x39).contains(scalar.value)
      || (0x41...0x46).contains(scalar.value)
      || (0x61...0x66).contains(scalar.value)
  }
}

/// 配布マニフェスト由来の環境変数・引数検証。`DISABLE_MCP_CONFIG_FILTERING` は禁止対象に含めない。
enum HarnessAdapterEnvValidator {
  static let forbiddenExactKeys: Set<String> = {
    let base = [
      "PATH", "HOME", "SHELL", "USER", "TMPDIR", "IFS", "ENV", "BASH_ENV",
      "ZDOTDIR", "FPATH",
      "NODE_OPTIONS", "NODE_PATH", "NODE_TLS_REJECT_UNAUTHORIZED", "NODE_EXTRA_CA_CERTS",
      "NODE_USE_ENV_PROXY", "NODE_REPL_EXTERNAL_MODULE", "NODE_V8_COVERAGE",
      "OPENSSL_CONF", "OPENSSL_MODULES", "OPENSSL_ENGINES",
      "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY",
      "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE", "REQUESTS_CA_BUNDLE",
      "GIT_SSL_NO_VERIFY", "GIT_SSL_CAINFO",
      "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS",
      "GIT_SSH_COMMAND", "GIT_SSH", "GIT_EXEC_PATH", "SSH_ASKPASS", "GIT_ASKPASS",
      "ORBE_RUN_TOKEN", "ORBE_RUN_TOOLS",
    ]
    let markers = OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers
    return Set((base + markers).map { $0.uppercased() })
  }()

  static let forbiddenPrefixes = [
    "DYLD_", "LD_", "ORBE_", "PYTHON", "PERL5", "RUBY", "GIT_CONFIG_", "NPM_CONFIG_",
  ]

  static func validate(_ env: [String: String]) throws -> [String: String] {
    for (key, value) in env {
      let safeKey = HarnessTextSanitizer.sanitizeTitle(key)
      guard isValidEnvKey(key) else {
        throw HarnessAdapterError.invalidEnvironmentVariable("不正な環境変数キー: \(safeKey)")
      }
      let upper = key.uppercased()
      if forbiddenExactKeys.contains(upper)
        || forbiddenPrefixes.contains(where: { upper.hasPrefix($0) })
      {
        throw HarnessAdapterError.invalidEnvironmentVariable("禁止された環境変数キー: \(safeKey)")
      }
      if containsControlOrNUL(value) {
        throw HarnessAdapterError.invalidEnvironmentVariable("環境変数 \(safeKey) の値に制御文字が含まれます")
      }
    }
    return env
  }

  private static func isValidEnvKey(_ key: String) -> Bool {
    let bytes = key.utf8
    guard let first = bytes.first, isASCIIAlphaOrUnderscore(first) else { return false }
    return bytes.dropFirst().allSatisfy {
      isASCIIAlphaOrUnderscore($0) || (0x30...0x39).contains($0)
    }
  }

  private static func isASCIIAlphaOrUnderscore(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F
  }

  static func validateArguments(_ args: [String]) throws -> [String] {
    for arg in args where arg.unicodeScalars.contains("\0") {
      throw HarnessAdapterError.invalidRegistryFormat("引数に NUL 文字が含まれます")
    }
    return args
  }

  private static func containsControlOrNUL(_ raw: String) -> Bool {
    raw.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
  }
}

/// `[@scope/]name[@X.Y.Z]` 形式の厳密な npm パッケージ指定。
struct HarnessAdapterPackageSpec: Equatable, Sendable {
  let packageName: String
  let explicitVersion: HarnessSemVer?

  static func isValidPackageName(_ name: String) -> Bool {
    guard let spec = try? parse(name) else { return false }
    return spec.explicitVersion == nil && spec.packageName == name
  }

  static func parse(_ raw: String) throws -> HarnessAdapterPackageSpec {
    let safeRaw = HarnessTextSanitizer.sanitizeTitle(raw)
    guard !raw.isEmpty,
      !raw.hasPrefix("-"), !raw.hasPrefix("."),
      !HarnessAdapterPathValidator.hasLeadingSlash(raw), !raw.hasPrefix("~"),
      !raw.contains("://"), !raw.contains("\\"), !raw.contains("..")
    else {
      throw HarnessAdapterError.invalidPackageSpec(safeRaw)
    }

    let scope: String?
    let remainder: Substring
    if raw.hasPrefix("@") {
      let afterAt = raw.dropFirst()
      guard let slash = afterAt.firstIndex(of: "/") else {
        throw HarnessAdapterError.invalidPackageSpec(safeRaw)
      }
      let scopePart = afterAt[..<slash]
      guard isValidSegment(scopePart) else {
        throw HarnessAdapterError.invalidPackageSpec(safeRaw)
      }
      scope = String(scopePart)
      remainder = afterAt[afterAt.index(after: slash)...]
    } else {
      scope = nil
      remainder = raw[...]
    }

    let nameAndVersion = remainder.split(separator: "@", omittingEmptySubsequences: false)
    guard nameAndVersion.count == 1 || nameAndVersion.count == 2 else {
      throw HarnessAdapterError.invalidPackageSpec(safeRaw)
    }
    let namePart = nameAndVersion[0]
    guard isValidSegment(namePart) else {
      throw HarnessAdapterError.invalidPackageSpec(safeRaw)
    }

    let explicitVersion: HarnessSemVer?
    if nameAndVersion.count == 2 {
      guard let parsed = HarnessSemVer(strict: String(nameAndVersion[1])) else {
        throw HarnessAdapterError.invalidPackageSpec(safeRaw)
      }
      explicitVersion = parsed
    } else {
      explicitVersion = nil
    }

    let fullName = scope.map { "@\($0)/\(namePart)" } ?? String(namePart)
    return HarnessAdapterPackageSpec(packageName: fullName, explicitVersion: explicitVersion)
  }

  func pinned(
    matching entryVersion: HarnessSemVer,
    args: [String],
    env: [String: String]
  ) throws -> HarnessAdapterDistribution.NPX {
    if let explicitVersion, explicitVersion != entryVersion {
      throw HarnessAdapterError.invalidPackageSpec(
        "\(packageName)@\(explicitVersion) がエントリ版 \(entryVersion) と一致しません")
    }
    return HarnessAdapterDistribution.NPX(
      packageName: packageName,
      version: entryVersion,
      args: args,
      env: env
    )
  }

  private static func isValidSegment(_ segment: Substring) -> Bool {
    guard let first = segment.unicodeScalars.first, isLowerAlnum(first) else { return false }
    guard !segment.contains("..") else { return false }
    return segment.unicodeScalars.allSatisfy {
      isLowerAlnum($0) || $0 == "." || $0 == "_" || $0 == "-"
    }
  }

  private static func isLowerAlnum(_ scalar: UnicodeScalar) -> Bool {
    (0x30...0x39).contains(scalar.value) || (0x61...0x7A).contains(scalar.value)
  }
}

/// 相対パス正規化と `realpath(3)` 厳密包含判定。
enum HarnessAdapterPathValidator {
  static let defaultMaxPathBytes = 1_024
  static let defaultMaxPathDepth = 64
  static let defaultMaxSymlinkTargetBytes = 1_024
  static let defaultMaxSymlinkHops = 16

  static func containsControlOrBackslash(_ raw: String) -> Bool {
    raw.unicodeScalars.contains {
      $0.value < 0x20 || (0x7F...0x9F).contains($0.value) || $0 == "\\"
    }
  }

  static func hasWindowsDrivePrefix(_ raw: String) -> Bool {
    let scalars = raw.unicodeScalars
    guard scalars.count >= 2 else { return false }
    let first = scalars[scalars.startIndex]
    let second = scalars[scalars.index(after: scalars.startIndex)]
    let isLetter = (0x41...0x5A).contains(first.value) || (0x61...0x7A).contains(first.value)
    return isLetter && second == ":"
  }

  static func normalizeRelativePath(
    _ raw: String,
    allowDirectoryMarker: Bool = false,
    maxBytes: Int = defaultMaxPathBytes,
    maxDepth: Int = defaultMaxPathDepth
  ) throws -> [String] {
    let safeRaw = HarnessTextSanitizer.sanitizeTitle(raw)
    guard !raw.isEmpty,
      raw.utf8.count <= maxBytes,
      !hasLeadingSlash(raw),
      !containsControlOrBackslash(raw),
      !hasWindowsDrivePrefix(raw)
    else {
      throw HarnessAdapterError.invalidRelativePath(safeRaw)
    }

    let trimmed = allowDirectoryMarker && hasTrailingSlash(raw) ? dropTrailingSlashUTF8(raw) : raw
    let parts = splitSlashUTF8(trimmed)
    var components: [String] = []
    components.reserveCapacity(parts.count)
    for part in parts {
      if part.isEmpty || isDotDotUTF8(part) {
        throw HarnessAdapterError.invalidRelativePath(safeRaw)
      }
      if isDotUTF8(part) { continue }
      components.append(part)
    }

    guard components.count <= maxDepth else {
      throw HarnessAdapterError.invalidRelativePath(safeRaw)
    }
    if !allowDirectoryMarker, components.isEmpty {
      throw HarnessAdapterError.invalidRelativePath(safeRaw)
    }
    return components
  }

  static func normalizeRelativePathString(_ raw: String) throws -> String {
    try normalizeRelativePath(raw).joined(separator: "/")
  }

  static func canonicalRealPath(_ path: String) -> String? {
    canonicalRealPathWithErrno(path).path
  }
}
