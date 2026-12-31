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
    withReadLock(for: kind) {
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

      guard let realRoot = HarnessPOSIXConfinement.resolvedPath(forFD: rootFD) else {
        return .corrupt(.ioFailure("adapters ルートの実体パスを解決できません"))
      }

      for _ in 0..<2 {
        let outcome = attemptLoadManagedAdapter(rootFD: rootFD, realRoot: realRoot, kind: kind)
        switch outcome {
        case .resolved(let lookup):
          return lookup
        case .retry:
          continue
        case .failedGeneration(let generation, let error):
          switch recheckAfterGenerationFailure(
            rootFD: rootFD, kind: kind, previousGeneration: generation)
          {
          case .notInstalled:
            return .notInstalled
          case .retry:
            continue
          case .confirmFailure:
            return .corrupt(error)
          }
        }
      }
      return .corrupt(.ioFailure("current.json の読込が並行更新により確定できませんでした"))
    }
  }

  static func verifyAdapterDirectory(
    _ adapterDir: URL,
    expectedKind: HarnessAgentKind
  ) throws -> VerifiedManagedAdapter {
    let adapterFD = Darwin.open(adapterDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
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

  static func verifyAdapterDirectory(
    adapterFD: Int32,
    expectedKind: HarnessAgentKind,
    expectedRealPayload: String?
  ) throws -> VerifiedManagedAdapter {
    let payloadFD = openat(
      adapterFD, payloadDirectoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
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

    guard let realPayload = HarnessPOSIXConfinement.resolvedPath(forFD: payloadFD) else {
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
    let kindFD: Int32
    do {
      guard let opened = try openOptionalKindDir(rootFD: rootFD, kind: kind) else {
        return .resolved(.notInstalled)
      }
      kindFD = opened
    } catch let error as HarnessAdapterError {
      return .resolved(.corrupt(error))
    } catch {
      return .resolved(.corrupt(.ioFailure(error.localizedDescription)))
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
      if let entryError = validateAllowedKindEntries(in: kindFD, kind: kind) {
        return .resolved(.corrupt(entryError))
      }
      pointer = parsed
    }

    do {
      let verified = try openAndVerifyGeneration(
        kindFD: kindFD, realRoot: realRoot, kind: kind, generation: pointer.generation)
      return .resolved(.installed(verified))
    } catch let error as HarnessAdapterError {
      return .failedGeneration(pointer.generation, error)
    } catch {
      return .failedGeneration(pointer.generation, .ioFailure(error.localizedDescription))
    }
  }

  private static func openAndVerifyGeneration(
    kindFD: Int32,
    realRoot: String,
    kind: HarnessAgentKind,
    generation: String
  ) throws -> VerifiedManagedAdapter {
    guard let versionsFD = try openOptionalVersionsDir(kindFD: kindFD, kind: kind) else {
      throw HarnessAdapterError.corruptManagedAdapter(kind, "versions ディレクトリが不在です")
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
    let genFD = openat(versionsFD, generation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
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
    let kindFD: Int32
    do {
      guard let opened = try openOptionalKindDir(rootFD: rootFD, kind: kind) else {
        return .notInstalled
      }
      kindFD = opened
    } catch {
      return .confirmFailure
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
    let fd: Int32
    switch HarnessManagedDirectory.openOptionalExactFile(
      parentFD: adapterFD, name: manifestFileName)
    {
    case .opened(let opened):
      fd = opened
    case .absent, .invalidType:
      throw HarnessAdapterError.corruptManagedAdapter(
        kind, "manifest.json が不在またはシンボリックリンクです")
    case .nameMismatch:
      throw HarnessAdapterError.corruptManagedAdapter(
        kind, "manifest.json のファイル名表記が正規名と一致しません")
    case .ioFailure(let message):
      throw HarnessAdapterError.ioFailure(message)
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
