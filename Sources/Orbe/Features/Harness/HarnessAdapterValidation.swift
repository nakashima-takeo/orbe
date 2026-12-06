import CryptoKit
import Darwin
import Foundation

/// HTTPS 限定・非空ホスト・資格情報なし・制御文字/空白なしの URL 検証。
enum HarnessAdapterURLPolicy {
  static func validateHTTPS(_ url: URL) throws -> URL {
    let raw = url.absoluteString
    guard !raw.isEmpty, !containsDisallowedURLScalar(raw) else {
      throw HarnessAdapterError.insecureURL(raw)
    }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
      components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty,
      url.user == nil, url.password == nil,
      components.user == nil, components.password == nil,
      components.percentEncodedUser == nil, components.percentEncodedPassword == nil
    else {
      throw HarnessAdapterError.insecureURL(raw)
    }
    return url
  }

  static func validateHTTPSString(_ raw: String) throws -> URL {
    guard !raw.isEmpty, !containsDisallowedURLScalar(raw),
      let url = URL(string: raw, encodingInvalidCharacters: false)
    else {
      throw HarnessAdapterError.insecureURL(raw)
    }
    return try validateHTTPS(url)
  }

  static func optionalHTTPS(_ raw: String?) -> URL? {
    guard let raw else { return nil }
    return try? validateHTTPSString(raw)
  }

  static func validateZipArchiveURL(_ raw: String) throws -> URL {
    let url = try validateHTTPSString(raw)
    guard url.pathExtension.lowercased() == "zip" else {
      throw HarnessAdapterError.invalidRegistryFormat("archive は .zip 形式である必要があります: \(raw)")
    }
    return url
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
      throw HarnessAdapterError.invalidChecksum(raw)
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
      "NODE_OPTIONS", "NODE_PATH", "ORBE_RUN_TOKEN", "ORBE_RUN_TOOLS",
    ]
    let markers = OrbeRuntimeEnv.markerNames + OrbeRuntimeEnv.inheritedSessionMarkers
    return Set((base + markers).map { $0.uppercased() })
  }()

  static let forbiddenPrefixes = ["DYLD_", "LD_", "ORBE_", "PYTHON"]

  static func validate(_ env: [String: String]) throws -> [String: String] {
    for (key, value) in env {
      guard !key.isEmpty,
        key.unicodeScalars.allSatisfy({
          $0.isASCII && $0 != "=" && $0 != "\0" && $0.value >= 0x20 && $0.value != 0x7F
        })
      else {
        throw HarnessAdapterError.invalidEnvironmentVariable("不正な環境変数キー: \(key)")
      }
      let upper = key.uppercased()
      if forbiddenExactKeys.contains(upper)
        || forbiddenPrefixes.contains(where: { upper.hasPrefix($0) })
      {
        throw HarnessAdapterError.invalidEnvironmentVariable("禁止された環境変数キー: \(key)")
      }
      if containsControlOrNUL(value) {
        throw HarnessAdapterError.invalidEnvironmentVariable("環境変数 \(key) の値に制御文字が含まれます")
      }
    }
    return env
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

  var unscopedName: String {
    packageName.split(separator: "/").last.map(String.init) ?? packageName
  }

  static func isValidPackageName(_ name: String) -> Bool {
    guard let spec = try? parse(name) else { return false }
    return spec.explicitVersion == nil && spec.packageName == name
  }

  static func parse(_ raw: String) throws -> HarnessAdapterPackageSpec {
    guard !raw.isEmpty,
      !raw.hasPrefix("-"), !raw.hasPrefix("."), !raw.hasPrefix("/"), !raw.hasPrefix("~"),
      !raw.contains("://"), !raw.contains("\\"), !raw.contains("..")
    else {
      throw HarnessAdapterError.invalidPackageSpec(raw)
    }

    let scope: String?
    let remainder: Substring
    if raw.hasPrefix("@") {
      let afterAt = raw.dropFirst()
      guard let slash = afterAt.firstIndex(of: "/") else {
        throw HarnessAdapterError.invalidPackageSpec(raw)
      }
      let scopePart = afterAt[..<slash]
      guard isValidSegment(scopePart) else {
        throw HarnessAdapterError.invalidPackageSpec(raw)
      }
      scope = String(scopePart)
      remainder = afterAt[afterAt.index(after: slash)...]
    } else {
      scope = nil
      remainder = raw[...]
    }

    let nameAndVersion = remainder.split(separator: "@", omittingEmptySubsequences: false)
    guard nameAndVersion.count == 1 || nameAndVersion.count == 2 else {
      throw HarnessAdapterError.invalidPackageSpec(raw)
    }
    let namePart = nameAndVersion[0]
    guard isValidSegment(namePart) else {
      throw HarnessAdapterError.invalidPackageSpec(raw)
    }

    let explicitVersion: HarnessSemVer?
    if nameAndVersion.count == 2 {
      guard let parsed = HarnessSemVer(strict: String(nameAndVersion[1])) else {
        throw HarnessAdapterError.invalidPackageSpec(raw)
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
    guard !raw.isEmpty,
      raw.utf8.count <= maxBytes,
      !raw.hasPrefix("/"),
      !containsControlOrBackslash(raw),
      !hasWindowsDrivePrefix(raw)
    else {
      throw HarnessAdapterError.invalidRelativePath(raw)
    }

    let trimmed = allowDirectoryMarker && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
    let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
    var components: [String] = []
    components.reserveCapacity(parts.count)
    for part in parts {
      if part.isEmpty || part == ".." {
        throw HarnessAdapterError.invalidRelativePath(raw)
      }
      if part == "." { continue }
      components.append(String(part))
    }

    guard components.count <= maxDepth else {
      throw HarnessAdapterError.invalidRelativePath(raw)
    }
    if !allowDirectoryMarker, components.isEmpty {
      throw HarnessAdapterError.invalidRelativePath(raw)
    }
    return components
  }

  static func normalizeRelativePathString(_ raw: String) throws -> String {
    try normalizeRelativePath(raw).joined(separator: "/")
  }

  static func canonicalRealPath(_ path: String) -> String? {
    guard let resolved = Darwin.realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  static func isStrictlyInside(realPath: String, realRoot: String) -> Bool {
    guard !realPath.isEmpty, !realRoot.isEmpty, realPath != realRoot else { return false }
    let prefix = realRoot == "/" ? "/" : realRoot + "/"
    return realPath.hasPrefix(prefix)
  }
}
