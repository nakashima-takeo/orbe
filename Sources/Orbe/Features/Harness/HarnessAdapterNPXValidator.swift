import Darwin
import Foundation

/// 本番・スタブ共通で実行する `npx` 導入後検証。
enum HarnessAdapterNPXValidator {
  private static let maxPackageJSONBytes = 2 * 1024 * 1024
  private static let shebangProbeBytes = 256
  private static let nodeExtensions: Set<String> = ["js", "mjs", "cjs"]
  private static let envOptionsWithArgument: Set<String> = [
    "-u", "-C", "-P", "--unset", "--chdir",
  ]

  struct ValidatedEntry: Equatable, Sendable {
    let entryRelativePath: String
    let runtime: HarnessNPXRuntime
  }

  static func validateInstalledPackage(
    in payloadDir: URL,
    packageName: String,
    expectedVersion: HarnessSemVer
  ) throws -> ValidatedEntry {
    guard HarnessAdapterPackageSpec.isValidPackageName(packageName) else {
      throw HarnessAdapterError.invalidPackageSpec(HarnessTextSanitizer.sanitizeTitle(packageName))
    }
    let payloadFD = Darwin.open(payloadDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard payloadFD >= 0 else {
      throw mapOpenError(errno, notFoundMessage: "payload ディレクトリを開けません")
    }
    defer { Darwin.close(payloadFD) }

    guard let realPayload = HarnessAdapterPathValidator.canonicalPath(ofFD: payloadFD) else {
      throw HarnessAdapterError.ioFailure("payload の実体パスを解決できません")
    }

    let realPackageDir = try mapResolution {
      try HarnessAdapterPathValidator.verifyNPXPackageDirectory(
        payloadFD: payloadFD, realPayload: realPayload, packageName: packageName)
    }
    let pkgJSON = try readPackageJSON(
      realPackageDir: realPackageDir, realPayload: realPayload,
      payloadFD: payloadFD, packageName: packageName)
    guard pkgJSON["name"]?.stringValue == packageName else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json の name が一致しません")
    }
    guard pkgJSON["version"]?.stringValue == expectedVersion.description else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json の version が一致しません")
    }

    let rawBin = try selectBinEntry(from: pkgJSON["bin"], packageName: packageName)
    let binNormalized = try normalizePackagePath(rawBin).joined(separator: "/")
    let entryRelativePath = "node_modules/\(packageName)/\(binNormalized)"
    let entryComponents = try normalizePackagePath(entryRelativePath)
    guard
      HarnessAdapterPathValidator.hasNPXEntryPrefix(
        components: entryComponents, packageName: packageName)
    else {
      throw HarnessAdapterError.invalidInstalledPackage(
        "bin エントリポイントが node_modules/\(packageName)/ 配下ではありません")
    }

    let target = try mapResolution {
      try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: entryComponents, rootFD: payloadFD, realRoot: realPayload)
    }
    guard
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: target.realPath, realRoot: realPackageDir)
    else {
      throw HarnessAdapterError.invalidInstalledPackage("bin エントリポイントがパッケージ配下外を指しています")
    }

    try mapResolution {
      try HarnessAdapterPathValidator.validateSymlinks(
        under: payloadDir, maxHops: HarnessAdapterPathValidator.defaultMaxSymlinkHops)
    }

    let runtime = try detectRuntime(realTargetPath: target.realPath, mode: target.mode)
    return ValidatedEntry(entryRelativePath: entryRelativePath, runtime: runtime)
  }

  private static func readPackageJSON(
    realPackageDir: String,
    realPayload: String,
    payloadFD: Int32,
    packageName: String
  ) throws -> [String: HarnessJSONValue] {
    let relComponents = try normalizePackagePath("node_modules/\(packageName)/package.json")
    let resolved = try mapResolution {
      try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: relComponents, rootFD: payloadFD, realRoot: realPayload)
    }
    guard
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: resolved.realPath, realRoot: realPackageDir)
    else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json がパッケージ配下外を指しています")
    }

    let fd = Darwin.open(resolved.realPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
      throw mapOpenError(errno, notFoundMessage: "package.json を開けません")
    }
    defer { Darwin.close(fd) }

    let data = try mapResolution {
      try HarnessAdapterPathValidator.readRegularFileFD(
        fd: fd, maxBytes: maxPackageJSONBytes, label: "package.json")
    }
    guard let parsed = HarnessJSONValue.parse(line: data), case .object(let obj) = parsed else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json の解析に失敗しました")
    }
    return obj
  }

  private static func selectBinEntry(
    from binValue: HarnessJSONValue?,
    packageName: String
  ) throws -> String {
    guard let binValue else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json に bin が定義されていません")
    }
    switch binValue {
    case .string(let path):
      guard !path.isEmpty else {
        throw HarnessAdapterError.invalidInstalledPackage("package.json の bin が空です")
      }
      return path
    case .object(let map):
      guard !map.isEmpty else {
        throw HarnessAdapterError.invalidInstalledPackage("package.json の bin 辞書が空です")
      }
      var stringMap: [String: String] = [:]
      for (key, value) in map {
        guard case .string(let path) = value, !path.isEmpty else {
          let safeKey = HarnessTextSanitizer.sanitizeTitle(key)
          throw HarnessAdapterError.invalidInstalledPackage("package.json の bin.\(safeKey) が不正です")
        }
        stringMap[key] = path
      }
      let unscoped = HarnessAdapterPathValidator.splitSlashUTF8(packageName).last ?? packageName
      if let exact = stringMap[unscoped] { return exact }
      if stringMap.count == 1, let single = stringMap.values.first { return single }
      throw HarnessAdapterError.invalidInstalledPackage("package.json の bin エントリを一意に特定できません")
    default:
      throw HarnessAdapterError.invalidInstalledPackage("package.json の bin の型が不正です")
    }
  }

  private static func detectRuntime(
    realTargetPath: String,
    mode: mode_t
  ) throws -> HarnessNPXRuntime {
    let ext = URL(fileURLWithPath: realTargetPath).pathExtension.lowercased()
    if nodeExtensions.contains(ext) || hasNodeShebang(at: realTargetPath) {
      return .node
    }
    if (mode & 0o100) == 0 {
      guard chmod(realTargetPath, (mode & 0o777) | 0o100) == 0 else {
        throw HarnessAdapterError.ioFailure(
          "直接実行エントリへの実行権限付与に失敗しました（\(String(cString: strerror(errno)))）")
      }
    }
    return .direct
  }

  private static func hasNodeShebang(at path: String) -> Bool {
    guard let prefix = readFilePrefix(at: path, maxBytes: shebangProbeBytes),
      prefix.count >= 2, prefix[0] == 0x23, prefix[1] == 0x21
    else { return false }
    let lineEnd = prefix[2...].firstIndex { $0 == 0x0A || $0 == 0x0D } ?? prefix.count
    guard let line = String(bytes: prefix[2..<lineEnd], encoding: .utf8) else { return false }
    return isNodeShebangLine(line)
  }

  private static func readFilePrefix(at path: String, maxBytes: Int) -> [UInt8]? {
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    defer { Darwin.close(fd) }
    var buf = [UInt8](repeating: 0, count: maxBytes)
    var count = 0
    while count < maxBytes {
      let n = buf.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return 0 }
        return Darwin.read(fd, base.advanced(by: count), maxBytes - count)
      }
      if n > 0 {
        count += n
        continue
      }
      if n < 0, errno == EINTR { continue }
      break
    }
    return Array(buf[0..<count])
  }

  static func isNodeShebangLine(_ line: String) -> Bool {
    let tokens = splitASCIIWhitespace(line)
    guard let first = tokens.first else { return false }
    if lastPathSegmentUTF8(first) == "node" { return true }
    guard lastPathSegmentUTF8(first) == "env" else { return false }

    var queue = Array(tokens.dropFirst())
    var index = 0
    var parsingOptions = true
    var usedSplitString = false

    while index < queue.count {
      let token = usedSplitString ? stripOuterQuotes(queue[index]) : queue[index]
      if parsingOptions, token.utf8.first == 0x2D {
        if token == "--" {
          parsingOptions = false
          index += 1
          continue
        }
        let step = consumeEnvOption(token, usedSplitString: &usedSplitString)
        if let injected = step.injected, !injected.isEmpty {
          queue.insert(injected, at: index + 1)
        }
        index += step.advance
        continue
      }
      if token.utf8.contains(0x3D) {
        index += 1
        continue
      }
      return lastPathSegmentUTF8(token) == "node"
    }
    return false
  }

  private static func consumeEnvOption(
    _ token: String,
    usedSplitString: inout Bool
  ) -> (advance: Int, injected: String?) {
    if envOptionsWithArgument.contains(token) { return (2, nil) }
    if token == "-S" || token == "--split-string" {
      usedSplitString = true
      return (1, nil)
    }
    let splitPrefix = "--split-string=".utf8
    if token.utf8.starts(with: splitPrefix) {
      usedSplitString = true
      let rest = String(bytes: token.utf8.dropFirst(splitPrefix.count), encoding: .utf8)
      return (1, rest.map(stripOuterQuotes))
    }
    if token.utf8.starts(with: "--".utf8) { return (1, nil) }

    let bytes = Array(token.utf8.dropFirst())
    for (pos, byte) in bytes.enumerated() {
      if byte == 0x75 || byte == 0x43 || byte == 0x50 {  // -u, -C, -P
        return (pos == bytes.count - 1 ? 2 : 1, nil)
      }
      if byte == 0x53 {  // -S
        usedSplitString = true
        let rest = String(bytes: bytes[(pos + 1)...], encoding: .utf8)
        return (1, rest.map(stripOuterQuotes))
      }
    }
    return (1, nil)
  }

  private static func splitASCIIWhitespace(_ raw: String) -> [String] {
    raw.utf8.split(whereSeparator: { $0 == 0x20 || $0 == 0x09 }).compactMap {
      String(bytes: $0, encoding: .utf8)
    }
  }

  private static func lastPathSegmentUTF8(_ token: String) -> String {
    let bytes = Array(token.utf8)
    let start = bytes.lastIndex(of: 0x2F).map { $0 + 1 } ?? 0
    return String(bytes: bytes[start...], encoding: .utf8) ?? ""
  }

  private static func stripOuterQuotes(_ token: String) -> String {
    var slice = token.utf8[...]
    if let first = slice.first, first == 0x22 || first == 0x27 { slice = slice.dropFirst() }
    if let last = slice.last, last == 0x22 || last == 0x27 { slice = slice.dropLast() }
    return String(bytes: slice, encoding: .utf8) ?? token
  }

  private static func normalizePackagePath(_ raw: String) throws -> [String] {
    do {
      return try HarnessAdapterPathValidator.normalizeRelativePath(raw)
    } catch HarnessAdapterError.invalidRelativePath(let detail) {
      throw HarnessAdapterError.invalidInstalledPackage("相対パスが不正です: \(detail)")
    }
  }

  private static func mapResolution<T>(_ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidInstalledPackage)
    }
  }

  private static func mapOpenError(_ code: Int32, notFoundMessage: String) -> HarnessAdapterError {
    if code == ENOENT || code == ELOOP || code == ENOTDIR || code == EISDIR || code == ENAMETOOLONG
    {
      return .invalidInstalledPackage(notFoundMessage)
    }
    return .ioFailure("\(notFoundMessage)（\(String(cString: strerror(code)))）")
  }
}
