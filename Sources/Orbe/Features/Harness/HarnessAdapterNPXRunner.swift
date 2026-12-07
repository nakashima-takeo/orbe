import Darwin
import Foundation

/// `npm install` の外部起動のみを担う純 I/O プロトコル。
/// 導入後の `package.json` 版一致・`bin` 解決・symlink 検査・ランタイム判定は共通パスで実行する。
protocol HarnessAdapterNPXRunner: Sendable {
  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws
}

/// テスト隔離用の `npx` 導入ランナー生成点。
enum HarnessAdapterNPXRunnerFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any HarnessAdapterNPXRunner)?

  static func make() -> any HarnessAdapterNPXRunner {
    makeOverride?() ?? BackgroundProcessHarnessAdapterNPXRunner()
  }
}

/// テスト環境で `npm` 起動と外部通信を遮断するランナー実装。
struct BlockedHarnessAdapterNPXRunner: HarnessAdapterNPXRunner {
  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws {
    throw HarnessAdapterError.networkBlockedInTest
  }
}

/// `BackgroundProcess` を用いて `--ignore-scripts` 固定版 `npm install` を実行する本番ランナー。
struct BackgroundProcessHarnessAdapterNPXRunner: HarnessAdapterNPXRunner {
  static let elapsedLimit: TimeInterval = 300
  static let idleLimit: TimeInterval = 120
  static let captureLimit = 65_536

  private final class ProcessBox: @unchecked Sendable {
    let process: BackgroundProcess
    init(_ process: BackgroundProcess) { self.process = process }
  }

  static func buildArguments(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL
  ) -> [String] {
    [
      "install",
      "--prefix", payloadDirectory.path,
      "--cache", cacheDirectory.path,
      "--no-audit",
      "--no-fund",
      "--save-exact",
      "--ignore-scripts",
      "--omit=dev",
      "--include=optional",
      "--no-global",
      "--location=project",
      "--no-dry-run",
      "--no-package-lock-only",
      "--workspaces=false",
      "--",
      pinnedPackage,
    ]
  }

  /// 親環境の `npm_config_*`（大小非区別）を除去しつつ、プロキシ・CA 変数と `~/.npmrc` は維持する。
  static func buildEnvironment(
    base: [String: String]?,
    shellPATH: String,
    cacheDirectory: URL
  ) -> [String: String] {
    var env = HarnessProcess.sanitizedEnvironment(from: base)
    for key in env.keys where key.lowercased().hasPrefix("npm_config_") {
      env.removeValue(forKey: key)
    }
    env["PATH"] = shellPATH
    env["npm_config_cache"] = cacheDirectory.path
    env["npm_config_update_notifier"] = "false"
    env["npm_config_fund"] = "false"
    env["npm_config_audit"] = "false"
    return env
  }

  func installPackage(
    pinnedPackage: String,
    payloadDirectory: URL,
    cacheDirectory: URL,
    npmExecutable: String,
    environment: [String: String]
  ) async throws {
    try Task.checkCancellation()
    let spec = BackgroundProcess.Spec(
      executable: npmExecutable,
      arguments: Self.buildArguments(
        pinnedPackage: pinnedPackage,
        payloadDirectory: payloadDirectory,
        cacheDirectory: cacheDirectory
      ),
      environment: environment,
      directory: payloadDirectory.path,
      stdin: nil,
      elapsedLimit: Self.elapsedLimit,
      idleLimit: Self.idleLimit,
      stdout: .collect(.init(limit: Self.captureLimit, overflowStops: false)),
      stderr: .init(limit: Self.captureLimit, overflowStops: false)
    )
    let box = ProcessBox(BackgroundProcess(spec))
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: box.process.run())
        }
      }
    } onCancel: {
      box.process.stop()
    }

    switch outcome.ending {
    case .exited(0):
      if Task.isCancelled { throw HarnessAdapterError.cancelled }
    case .stopped:
      throw HarnessAdapterError.cancelled
    case .exited(let code):
      let detail = formatStderrTail(outcome.stderr.data)
      let suffix = detail.isEmpty ? "" : ": \(detail)"
      throw HarnessAdapterError.packageInstallFailed("npm install が終了コード \(code) で失敗しました\(suffix)")
    case .signaled(let sig):
      throw HarnessAdapterError.packageInstallFailed("npm install がシグナル \(sig) で終了しました")
    case .limited(let limit):
      throw HarnessAdapterError.packageInstallFailed("npm install が上限（\(limit)）に達しました")
    case .launchFailed(let code):
      throw HarnessAdapterError.packageInstallFailed(
        "npm の起動に失敗しました（\(String(cString: strerror(code)))）")
    }
  }

  private func formatStderrTail(_ data: Data) -> String {
    HarnessTextSanitizer.sanitizeTitle(HarnessProcess.decodeUTF8Tail(data), limit: 300)
  }
}

/// 本番・スタブ共通で実行する `npx` 導入後検証。
enum HarnessAdapterNPXValidator {
  private static let maxPackageJSONBytes = 2 * 1024 * 1024
  private static let shebangProbeBytes = 256
  private static let nodeExtensions: Set<String> = ["js", "mjs", "cjs"]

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
      throw HarnessAdapterError.invalidPackageSpec(packageName)
    }
    let payloadFD = Darwin.open(payloadDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard payloadFD >= 0 else {
      throw HarnessAdapterError.invalidInstalledPackage("payload ディレクトリを開けません")
    }
    defer { Darwin.close(payloadFD) }

    guard let realPayload = HarnessAdapterPathValidator.canonicalRealPath(payloadDir.path) else {
      throw HarnessAdapterError.invalidInstalledPackage("payload の実体パスを解決できません")
    }

    let packageDir =
      payloadDir
      .appendingPathComponent("node_modules", isDirectory: true)
      .appendingPathComponent(packageName, isDirectory: true)
    var pkgDirStat = stat()
    guard let realPackageDir = HarnessAdapterPathValidator.canonicalRealPath(packageDir.path),
      HarnessAdapterPathValidator.isStrictlyInside(realPath: realPackageDir, realRoot: realPayload),
      stat(realPackageDir, &pkgDirStat) == 0,
      (pkgDirStat.st_mode & S_IFMT) == S_IFDIR
    else {
      throw HarnessAdapterError.invalidInstalledPackage("導入パッケージディレクトリが見つからないか境界外です")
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
    let binNormalized = try HarnessAdapterPathValidator.normalizeRelativePathString(rawBin)
    let entryRelativePath = "node_modules/\(packageName)/\(binNormalized)"
    let entryComponents = try HarnessAdapterPathValidator.normalizeRelativePath(entryRelativePath)
    let target: (realPath: String, mode: mode_t)
    do {
      target = try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: entryComponents, rootFD: payloadFD, realRoot: realPayload)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidInstalledPackage)
    }
    guard
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: target.realPath, realRoot: realPackageDir)
    else {
      throw HarnessAdapterError.invalidInstalledPackage("bin エントリポイントがパッケージ配下外を指しています")
    }

    do {
      try HarnessAdapterPathValidator.validateSymlinks(
        under: payloadDir, maxHops: HarnessAdapterPathValidator.defaultMaxSymlinkHops)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidInstalledPackage)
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
    let relComponents = try HarnessAdapterPathValidator.normalizeRelativePath(
      "node_modules/\(packageName)/package.json")
    let resolved: (realPath: String, mode: mode_t)
    do {
      resolved = try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: relComponents, rootFD: payloadFD, realRoot: realPayload)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidInstalledPackage)
    }
    guard
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: resolved.realPath, realRoot: realPackageDir)
    else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json がパッケージ配下外を指しています")
    }

    let fd = Darwin.open(resolved.realPath, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json を開けません")
    }
    defer { Darwin.close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
      st.st_size > 0, st.st_size <= maxPackageJSONBytes
    else {
      throw HarnessAdapterError.invalidInstalledPackage("package.json のサイズが不正です")
    }
    let data = try HarnessZipArchive.preadExact(
      fd: fd, offset: 0, count: Int(st.st_size), fileSize: UInt64(st.st_size))
    guard let parsed = HarnessJSONValue.parse(line: data),
      case .object(let obj) = parsed
    else {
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
          throw HarnessAdapterError.invalidInstalledPackage("package.json の bin.\(key) が不正です")
        }
        stringMap[key] = path
      }
      let unscoped = packageName.split(separator: "/").last.map(String.init) ?? packageName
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
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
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

  private static func isNodeShebangLine(_ line: String) -> Bool {
    let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    guard let first = tokens.first else { return false }
    let firstBase = URL(fileURLWithPath: first).lastPathComponent
    if firstBase == "node" { return true }
    guard firstBase == "env" else { return false }
    guard let command = tokens.dropFirst().first(where: { !$0.hasPrefix("-") && !$0.contains("=") })
    else { return false }
    return URL(fileURLWithPath: command).lastPathComponent == "node"
  }
}
