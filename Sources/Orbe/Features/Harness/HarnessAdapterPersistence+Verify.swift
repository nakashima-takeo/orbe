import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private enum RecheckAction {
    case notInstalled
    case retry
    case confirmFailure
  }

  static func loadManagedAdapter(
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) -> ManagedLookup {
    let rootFD: Int32
    do {
      guard let opened = try openAdaptersRoot(root, createIfMissing: false) else {
        return .notInstalled
      }
      rootFD = opened
    } catch let error as HarnessAdapterError {
      return .corrupt(error)
    } catch {
      return .corrupt(.ioFailure(error.localizedDescription))
    }
    defer { Darwin.close(rootFD) }

    guard let realRoot = HarnessAdapterPathValidator.canonicalPath(ofFD: rootFD) else {
      return .corrupt(.ioFailure("adapters ルートの実体パスを解決できません"))
    }

    for attempt in 0..<2 {
      let outcome = attemptLoadManagedAdapter(rootFD: rootFD, realRoot: realRoot, kind: kind)
      switch outcome {
      case .resolved(let lookup):
        return lookup
      case .retry where attempt == 0:
        continue
      case .retry:
        return .corrupt(.ioFailure("current.json の読込が並行更新により確定できませんでした"))
      case .failedGeneration(let generation, let error):
        switch recheckAfterGenerationFailure(
          rootFD: rootFD, kind: kind, previousGeneration: generation)
        {
        case .notInstalled:
          return .notInstalled
        case .retry where attempt == 0:
          continue
        case .retry, .confirmFailure:
          return .corrupt(error)
        }
      }
    }
    return .notInstalled
  }

  /// ステージング検証用の URL 入口。`O_NOFOLLOW` で開いて FD 検証へ委譲する。
  static func verifyAdapterDirectory(
    _ adapterDir: URL,
    expectedKind: HarnessAgentKind
  ) throws -> VerifiedManagedAdapter {
    let adapterFD = Darwin.open(adapterDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard adapterFD >= 0 else {
      let code = errno
      if code == ENOENT || code == ELOOP || code == ENOTDIR {
        throw HarnessAdapterError.corruptManagedAdapter(
          expectedKind, "アダプタディレクトリが不在または不正です")
      }
      throw HarnessAdapterError.ioFailure(
        "アダプタディレクトリを開けません（\(String(cString: strerror(code)))）")
    }
    defer { Darwin.close(adapterFD) }
    return try verifyAdapterDirectory(
      adapterFD: adapterFD, expectedKind: expectedKind, expectedRealPayload: nil)
  }

  /// 導入配置直前・`resolveCommand`・`inspect` で共用する単一導入物 FD 検証ヘルパ。
  static func verifyAdapterDirectory(
    adapterFD: Int32,
    expectedKind: HarnessAgentKind,
    expectedRealPayload: String?
  ) throws -> VerifiedManagedAdapter {
    let payloadFD = openat(adapterFD, payloadDirectoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard payloadFD >= 0 else {
      let code = errno
      if code == ENOENT || code == ELOOP || code == ENOTDIR {
        throw HarnessAdapterError.corruptManagedAdapter(
          expectedKind, "payload ディレクトリが不在または不正です")
      }
      throw HarnessAdapterError.ioFailure(
        "payload ディレクトリを開けません（\(String(cString: strerror(code)))）")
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
      manifest.installedAtMillis >= 0
    else {
      throw HarnessAdapterError.corruptManagedAdapter(
        expectedKind, "manifest.json のヘッダ情報が不正です")
    }

    guard let realPayload = HarnessAdapterPathValidator.canonicalPath(ofFD: payloadFD) else {
      throw HarnessAdapterError.ioFailure("payload の実体パスを解決できません")
    }
    if let expectedRealPayload, !realPayload.utf8.elementsEqual(expectedRealPayload.utf8) {
      throw HarnessAdapterError.unsafeManagedPath(
        "\(expectedKind.rawValue) の payload パスが期待位置と一致しません")
    }

    let realTarget: String
    switch manifest.distribution {
    case .binary(let bin):
      realTarget = try verifyBinaryTarget(
        bin, payloadFD: payloadFD, realPayload: realPayload, kind: expectedKind)
    case .npx(let npx):
      realTarget = try verifyNPXTarget(
        npx, payloadFD: payloadFD, realPayload: realPayload, kind: expectedKind)
    }
    return VerifiedManagedAdapter(manifest: manifest, realTargetPath: realTarget)
  }

  private enum AttemptOutcome {
    case resolved(ManagedLookup)
    case retry
    case failedGeneration(String, HarnessAdapterError)
  }

  private static func attemptLoadManagedAdapter(
    rootFD: Int32,
    realRoot: String,
    kind: HarnessAgentKind
  ) -> AttemptOutcome {
    let kindFD = openat(rootFD, kind.rawValue, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if kindFD < 0 {
      let code = errno
      if code == ENOENT { return .resolved(.notInstalled) }
      if code == ELOOP || code == ENOTDIR {
        return .resolved(.corrupt(.unsafeManagedPath("\(kind.rawValue) が実ディレクトリではありません")))
      }
      return .resolved(
        .corrupt(.ioFailure("\(kind.rawValue) を開けません（\(String(cString: strerror(code)))）")))
    }
    defer { Darwin.close(kindFD) }

    do {
      try assertOptionalRealSubdir(
        parentFD: kindFD, name: versionsDirectoryName,
        label: "\(kind.rawValue)/\(versionsDirectoryName)")
    } catch let error as HarnessAdapterError {
      return .resolved(.corrupt(error))
    } catch {
      return .resolved(.corrupt(.ioFailure(error.localizedDescription)))
    }

    let pointer: HarnessAdapterCurrentPointer
    switch readCurrentPointer(in: kindFD, kind: kind) {
    case .absent:
      switch classifyAbsentCurrentPointer(kindFD: kindFD, kind: kind) {
      case .notInstalled: return .resolved(.notInstalled)
      case .retry: return .retry
      case .corrupt(let error): return .resolved(.corrupt(error))
      }
    case .invalid(let error):
      return .resolved(.corrupt(error))
    case .present(let parsed):
      pointer = parsed
    }

    do {
      let verified = try openAndVerifyGeneration(
        kindFD: kindFD, realRoot: realRoot, kind: kind, generation: pointer.generation)
      return .resolved(.installed(verified))
    } catch let error as HarnessAdapterError {
      return .failedGeneration(pointer.generation, error)
    } catch {
      return .failedGeneration(
        pointer.generation, .corruptManagedAdapter(kind, error.localizedDescription))
    }
  }

  private static func openAndVerifyGeneration(
    kindFD: Int32,
    realRoot: String,
    kind: HarnessAgentKind,
    generation: String
  ) throws -> VerifiedManagedAdapter {
    let versionsFD = openat(kindFD, versionsDirectoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard versionsFD >= 0 else {
      let code = errno
      if code == ENOENT {
        throw HarnessAdapterError.corruptManagedAdapter(kind, "versions ディレクトリが不在です")
      }
      if code == ELOOP || code == ENOTDIR {
        throw HarnessAdapterError.unsafeManagedPath(
          "\(kind.rawValue)/\(versionsDirectoryName) が実ディレクトリではありません")
      }
      throw HarnessAdapterError.ioFailure(
        "versions ディレクトリを開けません（\(String(cString: strerror(code)))）")
    }
    defer { Darwin.close(versionsFD) }
    return try verifyGeneration(
      in: versionsFD, realRoot: realRoot, kind: kind, generation: generation)
  }

  static func verifyGeneration(
    in versionsFD: Int32,
    realRoot: String,
    kind: HarnessAgentKind,
    generation: String
  ) throws -> VerifiedManagedAdapter {
    let genFD = openat(versionsFD, generation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard genFD >= 0 else {
      let code = errno
      if code == ENOENT {
        throw HarnessAdapterError.corruptManagedAdapter(kind, "現行世代ディレクトリが不在です")
      }
      if code == ELOOP || code == ENOTDIR {
        throw HarnessAdapterError.corruptManagedAdapter(kind, "現行世代が実ディレクトリではありません")
      }
      throw HarnessAdapterError.ioFailure(
        "現行世代ディレクトリを開けません（\(String(cString: strerror(code)))）")
    }
    defer { Darwin.close(genFD) }

    let expectedRealPayload =
      "\(realRoot)/\(kind.rawValue)/\(versionsDirectoryName)/\(generation)/\(payloadDirectoryName)"
    return try verifyAdapterDirectory(
      adapterFD: genFD, expectedKind: kind, expectedRealPayload: expectedRealPayload)
  }

  private static func recheckAfterGenerationFailure(
    rootFD: Int32,
    kind: HarnessAgentKind,
    previousGeneration: String
  ) -> RecheckAction {
    let kindFD = openat(rootFD, kind.rawValue, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if kindFD < 0 {
      return errno == ENOENT ? .notInstalled : .confirmFailure
    }
    defer { Darwin.close(kindFD) }

    switch readCurrentPointer(in: kindFD, kind: kind) {
    case .absent:
      switch classifyAbsentCurrentPointer(kindFD: kindFD, kind: kind) {
      case .notInstalled: return .notInstalled
      case .retry: return .retry
      case .corrupt: return .confirmFailure
      }
    case .present(let latest):
      return latest.generation.utf8.elementsEqual(previousGeneration.utf8)
        ? .confirmFailure : .retry
    case .invalid:
      return .confirmFailure
    }
  }

  private static func readManifestBytes(adapterFD: Int32, kind: HarnessAgentKind) throws -> Data {
    let fd = openat(adapterFD, manifestFileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else {
      let code = errno
      if code == ENOENT || code == ELOOP || code == ENOTDIR || code == EISDIR {
        throw HarnessAdapterError.corruptManagedAdapter(
          kind, "manifest.json が不在またはシンボリックリンクです")
      }
      throw HarnessAdapterError.ioFailure(
        "manifest.json を開けません（\(String(cString: strerror(code)))）")
    }
    defer { Darwin.close(fd) }

    do {
      return try HarnessAdapterPathValidator.readRegularFileFD(
        fd: fd, maxBytes: maxManifestBytes, label: manifestFileName)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError { .corruptManagedAdapter(kind, $0) }
    }
  }

  private static func verifyBinaryTarget(
    _ bin: HarnessManagedDistribution.Binary,
    payloadFD: Int32,
    realPayload: String,
    kind: HarnessAgentKind
  ) throws -> String {
    guard bin.platform == supportedPlatform else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "非対応プラットフォーム: \(bin.platform)")
    }
    guard (try? HarnessAdapterURLPolicy.validateHTTPSString(bin.archiveURL)) != nil else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "archiveURL が不正です")
    }
    guard let normalizedSHA = try? HarnessAdapterIntegrity.normalizeSHA256(bin.sha256),
      bin.sha256.utf8.elementsEqual(normalizedSHA.utf8)
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "sha256 が不正または小文字正規化されていません")
    }
    guard (try? HarnessAdapterEnvValidator.validateArguments(bin.args)) != nil,
      (try? HarnessAdapterEnvValidator.validate(bin.env)) != nil
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "args または env が不正です")
    }
    guard let components = try? HarnessAdapterPathValidator.normalizeRelativePath(bin.cmd),
      components.joined(separator: "/").utf8.elementsEqual(bin.cmd.utf8)
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "cmd が不正または正規化されていません")
    }
    let target = try mapVerifyResolution(kind: kind) {
      try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: components, rootFD: payloadFD, realRoot: realPayload)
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
    payloadFD: Int32,
    realPayload: String,
    kind: HarnessAgentKind
  ) throws -> String {
    guard HarnessAdapterPackageSpec.isValidPackageName(npx.packageName) else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "packageName が不正です")
    }
    guard (try? HarnessAdapterEnvValidator.validateArguments(npx.args)) != nil,
      (try? HarnessAdapterEnvValidator.validate(npx.env)) != nil
    else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "args または env が不正です")
    }
    guard
      let components = try? HarnessAdapterPathValidator.normalizeRelativePath(
        npx.entryRelativePath),
      components.joined(separator: "/").utf8.elementsEqual(npx.entryRelativePath.utf8)
    else {
      throw HarnessAdapterError.corruptManagedAdapter(
        kind, "entryRelativePath が不正または正規化されていません")
    }
    guard
      HarnessAdapterPathValidator.hasNPXEntryPrefix(
        components: components, packageName: npx.packageName)
    else {
      throw HarnessAdapterError.corruptManagedAdapter(
        kind, "entryRelativePath が node_modules/\(npx.packageName)/ 配下ではありません")
    }
    let realPackageDir = try mapVerifyResolution(kind: kind) {
      try HarnessAdapterPathValidator.verifyNPXPackageDirectory(
        payloadFD: payloadFD, realPayload: realPayload, packageName: npx.packageName)
    }
    let target = try mapVerifyResolution(kind: kind) {
      try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: components, rootFD: payloadFD, realRoot: realPayload)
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

  private static func mapVerifyResolution<T>(
    kind: HarnessAgentKind,
    _ body: () throws -> T
  ) throws -> T {
    do {
      return try body()
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError { .corruptManagedAdapter(kind, $0) }
    }
  }
}
