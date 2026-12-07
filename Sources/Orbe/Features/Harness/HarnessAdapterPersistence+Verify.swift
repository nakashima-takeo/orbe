import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private static let maxManifestBytes = 1 * 1024 * 1024

  static func loadManagedAdapter(
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) -> ManagedLookup {
    if root.checkParentHarnessDir {
      switch inspectRealDirectoryState(at: root.url.deletingLastPathComponent().path) {
      case .absent: return .notInstalled
      case .realDirectory: break
      case .unsafe(let detail): return .unsafePath(detail)
      }
    }
    switch inspectRealDirectoryState(at: root.url.path) {
    case .absent: return .notInstalled
    case .realDirectory: break
    case .unsafe(let detail): return .unsafePath(detail)
    }

    let rootFD = Darwin.open(root.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if rootFD < 0 {
      if errno == ENOENT { return .notInstalled }
      return .unsafePath("adapters ルートを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(rootFD) }

    var st = stat()
    if fstatat(rootFD, kind.rawValue, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return .notInstalled }
      return .unsafePath(
        "\(kind.rawValue) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFDIR else {
      return .unsafePath("\(kind.rawValue) が実ディレクトリではありません")
    }

    let adapterDir = root.url.appendingPathComponent(kind.rawValue, isDirectory: true)
    do {
      return .installed(try verifyAdapterDirectory(adapterDir, expectedKind: kind))
    } catch let error as HarnessAdapterError {
      if case .corruptManagedAdapter = error { return .corrupt(error) }
      return .corrupt(.corruptManagedAdapter(kind, error.localizedDescription))
    } catch {
      return .corrupt(.corruptManagedAdapter(kind, error.localizedDescription))
    }
  }

  /// 導入スワップ直前・`resolveCommand`・`inspect` で共用する単一導入物検証ヘルパ。
  static func verifyAdapterDirectory(
    _ adapterDir: URL,
    expectedKind: HarnessAgentKind
  ) throws -> VerifiedManagedAdapter {
    let adapterFD = Darwin.open(adapterDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard adapterFD >= 0 else {
      throw HarnessAdapterError.corruptManagedAdapter(
        expectedKind, "アダプタディレクトリを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(adapterFD) }

    let payloadFD = openat(adapterFD, payloadDirectoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard payloadFD >= 0 else {
      throw HarnessAdapterError.corruptManagedAdapter(
        expectedKind, "payload ディレクトリが不在または不正です")
    }
    defer { Darwin.close(payloadFD) }

    let manifestData = try readManifestBytes(adapterFD: adapterFD, kind: expectedKind)
    let manifest: HarnessManagedAdapterManifest
    do {
      manifest = try JSONDecoder().decode(HarnessManagedAdapterManifest.self, from: manifestData)
    } catch {
      throw HarnessAdapterError.corruptManagedAdapter(
        expectedKind, "manifest.json の復号に失敗しました")
    }

    guard manifest.schemaVersion == HarnessManagedAdapterManifest.currentSchemaVersion,
      manifest.kind == expectedKind,
      manifest.registryId == expectedKind.registryId,
      manifest.version.isValid,
      manifest.installedAtMillis >= 0
    else {
      throw HarnessAdapterError.corruptManagedAdapter(
        expectedKind, "manifest.json のヘッダ情報が不正です")
    }

    let payloadURL = adapterDir.appendingPathComponent(payloadDirectoryName, isDirectory: true)
    guard let realPayload = HarnessAdapterPathValidator.canonicalRealPath(payloadURL.path) else {
      throw HarnessAdapterError.corruptManagedAdapter(
        expectedKind, "payload の実体パスを解決できません")
    }

    let realTarget: String
    switch manifest.distribution {
    case .binary(let bin):
      realTarget = try verifyBinaryTarget(
        bin, payloadURL: payloadURL, payloadFD: payloadFD, realPayload: realPayload,
        kind: expectedKind)
    case .npx(let npx):
      realTarget = try verifyNPXTarget(
        npx, payloadURL: payloadURL, payloadFD: payloadFD, realPayload: realPayload,
        kind: expectedKind)
    }
    return VerifiedManagedAdapter(manifest: manifest, realTargetPath: realTarget)
  }

  private static func readManifestBytes(adapterFD: Int32, kind: HarnessAgentKind) throws -> Data {
    let fd = openat(adapterFD, manifestFileName, O_RDONLY | O_NOFOLLOW)
    guard fd >= 0 else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "manifest.json が不在またはシンボリックリンクです")
    }
    defer { Darwin.close(fd) }

    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
      st.st_size > 0, st.st_size <= maxManifestBytes
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "manifest.json の種別またはサイズが不正です")
    }

    var data = Data()
    data.reserveCapacity(Int(st.st_size))
    var buf = [UInt8](repeating: 0, count: 16 * 1024)
    while true {
      let n = Darwin.read(fd, &buf, buf.count)
      if n > 0 {
        guard data.count + n <= maxManifestBytes else {
          throw HarnessAdapterError.corruptManagedAdapter(kind, "manifest.json がサイズ上限を超えています")
        }
        data.append(contentsOf: buf[0..<n])
        continue
      }
      if n == 0 { break }
      if errno == EINTR { continue }
      throw HarnessAdapterError.corruptManagedAdapter(kind, "manifest.json の読込に失敗しました")
    }
    return data
  }

  private static func verifyBinaryTarget(
    _ bin: HarnessManagedDistribution.Binary,
    payloadURL: URL,
    payloadFD: Int32,
    realPayload: String,
    kind: HarnessAgentKind
  ) throws -> String {
    guard bin.platform == supportedPlatform else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "非対応プラットフォーム: \(bin.platform)")
    }
    _ = try HarnessAdapterURLPolicy.validateHTTPSString(bin.archiveURL)
    let normalizedSHA = try HarnessAdapterIntegrity.normalizeSHA256(bin.sha256)
    guard bin.sha256 == normalizedSHA else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "sha256 が小文字正規化されていません")
    }
    _ = try HarnessAdapterEnvValidator.validateArguments(bin.args)
    _ = try HarnessAdapterEnvValidator.validate(bin.env)
    let components = try HarnessAdapterPathValidator.normalizeRelativePath(bin.cmd)
    guard components.joined(separator: "/").utf8.elementsEqual(bin.cmd.utf8) else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "cmd が正規化されていません")
    }
    let target: (realPath: String, mode: mode_t)
    do {
      target = try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: components, rootFD: payloadFD, realRoot: realPayload)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError { .corruptManagedAdapter(kind, $0) }
    }
    guard
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: target.realPath, realRoot: realPayload)
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "実行ファイルが payload 配下外を指しています")
    }
    guard access(target.realPath, X_OK) == 0 else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "実行ファイルに実行権限がありません")
    }
    return target.realPath
  }

  private static func verifyNPXTarget(
    _ npx: HarnessManagedDistribution.NPX,
    payloadURL: URL,
    payloadFD: Int32,
    realPayload: String,
    kind: HarnessAgentKind
  ) throws -> String {
    guard HarnessAdapterPackageSpec.isValidPackageName(npx.packageName) else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "packageName が不正です")
    }
    _ = try HarnessAdapterEnvValidator.validateArguments(npx.args)
    _ = try HarnessAdapterEnvValidator.validate(npx.env)
    let components = try HarnessAdapterPathValidator.normalizeRelativePath(npx.entryRelativePath)
    guard components.joined(separator: "/") == npx.entryRelativePath else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "entryRelativePath が正規化されていません")
    }
    let packageDir =
      payloadURL
      .appendingPathComponent("node_modules", isDirectory: true)
      .appendingPathComponent(npx.packageName, isDirectory: true)
    var pkgStat = stat()
    guard let realPackageDir = HarnessAdapterPathValidator.canonicalRealPath(packageDir.path),
      HarnessAdapterPathValidator.isStrictlyInside(realPath: realPackageDir, realRoot: realPayload),
      stat(realPackageDir, &pkgStat) == 0,
      (pkgStat.st_mode & S_IFMT) == S_IFDIR
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "パッケージディレクトリが不在または境界外です")
    }
    let target: (realPath: String, mode: mode_t)
    do {
      target = try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: components, rootFD: payloadFD, realRoot: realPayload)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError { .corruptManagedAdapter(kind, $0) }
    }
    guard
      HarnessAdapterPathValidator.isStrictlyInside(
        realPath: target.realPath, realRoot: realPackageDir)
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "エントリポイントがパッケージ配下外を指しています")
    }
    if npx.runtime == .direct, access(target.realPath, X_OK) != 0 {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "直接実行エントリに実行権限がありません")
    }
    return target.realPath
  }
}
