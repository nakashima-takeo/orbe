import Darwin
import Foundation

extension HarnessAdapterManager {
  private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let minIntervalNanos: UInt64 = 50_000_000
    private var lastEmitNanos: UInt64 = 0
    private var lastPercent: Int = -1

    func shouldEmit(current: Int64, total: Int64?) -> Bool {
      let now = DispatchTime.now().uptimeNanoseconds
      return lock.withLock {
        if let total, current >= total {
          lastEmitNanos = now
          lastPercent = total > 0 ? 100 : max(lastPercent, 0)
          return true
        }
        if current == 0 {
          lastEmitNanos = now
          lastPercent = max(lastPercent, 0)
          return true
        }
        if let total, total > 0 {
          let percent = Int((current * 100) / total)
          if percent > lastPercent {
            lastEmitNanos = now
            lastPercent = percent
            return true
          }
        }
        if now &- lastEmitNanos >= minIntervalNanos {
          lastEmitNanos = now
          return true
        }
        return false
      }
    }
  }

  static nonisolated func executeInstall(
    entry: HarnessRegistryEntry,
    requireUpgrade: Bool,
    deps: Dependencies,
    emitter: Emitter
  ) async throws -> HarnessManagedAdapterManifest {
    guard entry.id == entry.kind.registryId, entry.version.isValid else {
      throw HarnessAdapterError.invalidRegistryFormat("エントリ ID またはバージョンが不正です")
    }
    guard let targetPlatform = deps.targetPlatform else {
      throw HarnessAdapterError.unsupportedPlatform("Apple Silicon macOS（darwin-aarch64）のみ対応しています")
    }
    guard
      let root = HarnessAdapterPersistence.resolveRootLocation(
        customProvider: deps.customAdaptersFolder)
    else {
      throw HarnessAdapterError.stateDirectoryUnavailable
    }

    try verifyEligibility(for: entry, requireUpgrade: requireUpgrade, in: root)
    try Task.checkCancellation()
    HarnessAdapterPersistence.cleanupOrphanStaging(for: entry.kind, in: root)

    let job = try HarnessAdapterPersistence.createStagingJob(for: entry.kind, in: root)
    var activated = false
    defer {
      if !activated {
        HarnessAdapterPersistence.removeStagingJob(job, in: root)
      }
    }

    let manifestDistribution: HarnessManagedDistribution
    switch entry.distribution {
    case .binary(let bin):
      manifestDistribution = try await stageBinary(
        bin, targetPlatform: targetPlatform, job: job, deps: deps, emitter: emitter)
    case .npx(let npx):
      manifestDistribution = try await stageNPX(
        npx, entryVersion: entry.version, job: job, deps: deps, emitter: emitter)
    }

    try Task.checkCancellation()
    let manifest = HarnessManagedAdapterManifest(
      schemaVersion: HarnessManagedAdapterManifest.currentSchemaVersion,
      kind: entry.kind,
      registryId: entry.kind.registryId,
      version: entry.version,
      installedAtMillis: HarnessConversationPersistence.millis(deps.now()),
      distribution: manifestDistribution
    )
    try HarnessAdapterPersistence.writeManifest(manifest, to: job.manifestURL)
    _ = try HarnessAdapterPersistence.verifyAdapterDirectory(
      job.installDir, expectedKind: entry.kind)

    try await emitter.emitBoundary(.activating)
    try await HarnessAdapterPersistence.activateStaging(
      job, for: entry.kind, in: root, isKindInUse: deps.isKindInUse)
    activated = true
    return manifest
  }

  private static nonisolated func verifyEligibility(
    for entry: HarnessRegistryEntry,
    requireUpgrade: Bool,
    in root: HarnessAdapterPersistence.RootLocation
  ) throws {
    switch HarnessAdapterPersistence.loadManagedAdapter(for: entry.kind, in: root) {
    case .notInstalled:
      if requireUpgrade { throw HarnessAdapterError.adapterNotInstalled(entry.kind) }
    case .corrupt(let error):
      if case .corruptManagedAdapter = error, !requireUpgrade { return }
      throw error
    case .installed(let current):
      if entry.version < current.manifest.version {
        throw HarnessAdapterError.downgradeNotAllowed(
          entry.kind, installed: current.manifest.version, requested: entry.version)
      }
      if entry.version == current.manifest.version {
        if requireUpgrade {
          throw HarnessAdapterError.alreadyUpToDate(
            entry.kind, installed: current.manifest.version, requested: entry.version)
        }
        return
      }
      if requireUpgrade,
        case .binary = current.manifest.distribution,
        case .npx = entry.distribution
      {
        throw HarnessAdapterError.unsupportedDistributionSwitch(entry.kind)
      }
    }
  }

  private static nonisolated func stageBinary(
    _ bin: HarnessAdapterDistribution.Binary,
    targetPlatform: String,
    job: HarnessAdapterPersistence.StagingJob,
    deps: Dependencies,
    emitter: Emitter
  ) async throws -> HarnessManagedDistribution {
    guard bin.platform == targetPlatform else {
      throw HarnessAdapterError.unsupportedPlatform(bin.platform)
    }
    let (archiveURL, format) = try HarnessAdapterURLPolicy.validateArchiveURL(
      bin.archiveURL.absoluteString)
    let normalizedSHA = try HarnessAdapterIntegrity.normalizeSHA256(bin.sha256)
    let normalizedCmd = try HarnessAdapterPathValidator.normalizeRelativePathString(bin.cmd)
    let args = try HarnessAdapterEnvValidator.validateArguments(bin.args)
    let env = try HarnessAdapterEnvValidator.validate(bin.env)

    let downloadURL = job.jobDir.appendingPathComponent(format.stagingFileName)
    let dlThrottle = ProgressThrottle()
    try await emitter.emitBoundary(.downloading(bytesReceived: 0, totalBytes: nil))
    let totalBytes = try await deps.transport.downloadFile(
      from: archiveURL,
      to: downloadURL,
      maxBytes: deps.maxDownloadBytes
    ) { progress in
      if dlThrottle.shouldEmit(current: progress.bytesReceived, total: progress.totalBytes) {
        emitter.emitChunk(
          .downloading(bytesReceived: progress.bytesReceived, totalBytes: progress.totalBytes))
      }
    }
    try await emitter.emitBoundary(.downloading(bytesReceived: totalBytes, totalBytes: totalBytes))

    try await emitter.emitBoundary(.verifying)
    try HarnessAdapterIntegrity.verifySHA256(ofFileAt: downloadURL, expected: normalizedSHA)

    try Task.checkCancellation()
    let extractThrottle = ProgressThrottle()
    let totalEntries = try HarnessArchiveExtractor.extract(
      archiveURL: downloadURL,
      format: format,
      to: job.payloadDir,
      limits: deps.archiveLimits
    ) { processed, total in
      if extractThrottle.shouldEmit(current: Int64(processed), total: total.map(Int64.init)) {
        emitter.emitChunk(.extracting(entriesProcessed: processed, totalEntries: total))
      }
    }
    try await emitter.emitBoundary(
      .extracting(entriesProcessed: totalEntries, totalEntries: totalEntries))

    _ = Darwin.unlink(downloadURL.path)
    try ensureExecutableBitOnBinaryCmd(normalizedCmd, in: job.payloadDir)

    return .binary(
      HarnessManagedDistribution.Binary(
        platform: bin.platform,
        archiveURL: archiveURL.absoluteString,
        sha256: normalizedSHA,
        cmd: normalizedCmd,
        args: args,
        env: env
      ))
  }

  private static nonisolated func ensureExecutableBitOnBinaryCmd(
    _ normalizedCmd: String,
    in payloadDir: URL
  ) throws {
    let payloadFD = Darwin.open(payloadDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard payloadFD >= 0 else {
      throw HarnessAdapterError.ioFailure("payload ディレクトリを開けません")
    }
    defer { Darwin.close(payloadFD) }

    guard let realPayload = HarnessPOSIXConfinement.resolvedPath(forFD: payloadFD) else {
      throw HarnessAdapterError.ioFailure("payload の実体パスを解決できません")
    }
    let components = try HarnessAdapterPathValidator.normalizeRelativePath(normalizedCmd)
    let resolved: (realPath: String, mode: mode_t)
    do {
      resolved = try HarnessAdapterPathValidator.resolveContainedRegularFile(
        components: components, rootFD: payloadFD, realRoot: realPayload)
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidRelativePath)
    }
    if (resolved.mode & 0o100) == 0 {
      guard chmod(resolved.realPath, (resolved.mode & 0o777) | 0o100) == 0 else {
        throw HarnessAdapterError.ioFailure(
          "実行権限の付与に失敗しました（\(String(cString: strerror(errno)))）")
      }
    }
  }

  private static nonisolated func stageNPX(
    _ npx: HarnessAdapterDistribution.NPX,
    entryVersion: HarnessSemVer,
    job: HarnessAdapterPersistence.StagingJob,
    deps: Dependencies,
    emitter: Emitter
  ) async throws -> HarnessManagedDistribution {
    guard HarnessAdapterPackageSpec.isValidPackageName(npx.packageName),
      npx.version == entryVersion
    else {
      throw HarnessAdapterError.invalidPackageSpec(npx.pinnedPackage)
    }
    let args = try HarnessAdapterEnvValidator.validateArguments(npx.args)
    let env = try HarnessAdapterEnvValidator.validate(npx.env)

    let shellPATH = deps.pathProvider()
    try Task.checkCancellation()
    let toolchain = HarnessNodeToolchain.resolve(in: shellPATH)
    guard let npmExecutable = toolchain.npm, toolchain.node != nil else {
      throw HarnessAdapterError.missingNodeToolchain(missing: toolchain.missingForNPXInstall)
    }

    try await emitter.emitBoundary(.installingPackage)
    let stubPkgURL = job.payloadDir.appendingPathComponent("package.json")
    do {
      try Data("{\"private\":true}\n".utf8).write(to: stubPkgURL, options: .atomic)
    } catch {
      throw HarnessAdapterError.ioFailure(
        "仮 package.json の書込に失敗しました（\(error.localizedDescription)）")
    }

    let cacheName = "npm-cache"
    let cacheDir = job.jobDir.appendingPathComponent(cacheName, isDirectory: true)
    guard mkdir(cacheDir.path, 0o700) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "npm キャッシュディレクトリを作成できません（\(String(cString: strerror(errno)))）")
    }

    let npmEnv = BackgroundProcessHarnessAdapterNPXRunner.buildEnvironment(
      base: deps.baseEnvironment, shellPATH: shellPATH, cacheDirectory: cacheDir)
    try await deps.npxRunner.installPackage(
      pinnedPackage: npx.pinnedPackage,
      payloadDirectory: job.payloadDir,
      cacheDirectory: cacheDir,
      npmExecutable: npmExecutable,
      environment: npmEnv
    )

    let jobFD = Darwin.open(job.jobDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if jobFD >= 0 {
      defer { Darwin.close(jobFD) }
      try? HarnessAdapterPersistence.removeTreeRelative(parentFD: jobFD, name: cacheName)
    }

    try Task.checkCancellation()
    let validated = try HarnessAdapterNPXValidator.validateInstalledPackage(
      in: job.payloadDir, packageName: npx.packageName, expectedVersion: entryVersion)

    return .npx(
      HarnessManagedDistribution.NPX(
        packageName: npx.packageName,
        entryRelativePath: validated.entryRelativePath,
        runtime: validated.runtime,
        args: args,
        env: env
      ))
  }
}
