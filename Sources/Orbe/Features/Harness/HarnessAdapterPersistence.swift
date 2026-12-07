import Darwin
import Foundation

/// `harness/adapters/` の世代別不変配置・`current.json` 原子置換・FD 相対安全削除。
/// `harness/conversations/`（`StateDatabase` 管轄）の兄弟に配置し、DB 破損退避の影響外に置く。
enum HarnessAdapterPersistence {
  static let stagingDirectoryName = ".staging"
  static let versionsDirectoryName = "versions"
  static let currentPointerFileName = "current.json"
  static let dsStoreFileName = ".DS_Store"
  static let manifestFileName = "manifest.json"
  static let payloadDirectoryName = "payload"
  static let installDirectoryName = "install"
  static let supportedPlatform = "darwin-aarch64"
  static let maxCurrentPointerBytes = 64 * 1024
  static let maxManifestBytes = 1 * 1024 * 1024

  /// テスト専用 seam。`TestIsolation.beginCase()` が `caseDir/harness/adapters` へ無条件設定する。
  nonisolated(unsafe) static var folderOverride: URL?

  static var folder: URL? {
    if let override = folderOverride { return override }
    return StateDir.base()?
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("adapters", isDirectory: true)
  }

  /// 親 `harness/` の `O_NOFOLLOW` 検査は本番既定経路のみ行い、DI パス（`/tmp/...` 等）での誤拒否を避ける。
  struct RootLocation: Sendable {
    let url: URL
    let checkParentHarnessDir: Bool
  }

  struct VerifiedManagedAdapter: Equatable, Sendable {
    let manifest: HarnessManagedAdapterManifest
    let realTargetPath: String
  }

  enum ManagedLookup: Equatable, Sendable {
    case notInstalled
    case installed(VerifiedManagedAdapter)
    case corrupt(HarnessAdapterError)
  }

  struct StagingJob: Sendable {
    let jobName: String
    let jobDir: URL
    let installDir: URL
    let payloadDir: URL
    let manifestURL: URL
  }

  static func resolveRootLocation(customProvider: (() -> URL?)? = nil) -> RootLocation? {
    if let customProvider {
      guard let url = customProvider() else { return nil }
      return RootLocation(url: url, checkParentHarnessDir: false)
    }
    if let override = folderOverride {
      return RootLocation(url: override, checkParentHarnessDir: false)
    }
    guard
      let url = StateDir.base()?
        .appendingPathComponent("harness", isDirectory: true)
        .appendingPathComponent("adapters", isDirectory: true)
    else { return nil }
    return RootLocation(url: url, checkParentHarnessDir: true)
  }

  static func createStagingJob(
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) throws -> StagingJob {
    guard let rootFD = try openAdaptersRoot(root, createIfMissing: true) else {
      throw HarnessAdapterError.ioFailure("adapters ルートを開けません")
    }
    defer { Darwin.close(rootFD) }
    let stagingFD = try openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    defer { Darwin.close(stagingFD) }

    let jobName = "\(kind.rawValue)-\(UUID().uuidString)"
    let jobFD = try createExclusiveSubdir(parentFD: stagingFD, name: jobName)
    defer { Darwin.close(jobFD) }
    let installFD = try createExclusiveSubdir(parentFD: jobFD, name: installDirectoryName)
    defer { Darwin.close(installFD) }
    let payloadFD = try createExclusiveSubdir(parentFD: installFD, name: payloadDirectoryName)
    Darwin.close(payloadFD)

    let jobDir = root.url
      .appendingPathComponent(stagingDirectoryName, isDirectory: true)
      .appendingPathComponent(jobName, isDirectory: true)
    let installDir = jobDir.appendingPathComponent(installDirectoryName, isDirectory: true)
    let payloadDir = installDir.appendingPathComponent(payloadDirectoryName, isDirectory: true)
    return StagingJob(
      jobName: jobName,
      jobDir: jobDir,
      installDir: installDir,
      payloadDir: payloadDir,
      manifestURL: installDir.appendingPathComponent(manifestFileName)
    )
  }

  /// 新世代 `versions/<UUID>` を排他配置して `current.json` を原子置換する。
  /// 置換後に `@MainActor` で `isKindInUse` を評価し、非稼働時のみ旧世代を回収する。
  static func activateStaging(
    _ job: StagingJob,
    for kind: HarnessAgentKind,
    in root: RootLocation,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool
  ) async throws {
    try Task.checkCancellation()
    guard let rootFD = try openAdaptersRoot(root, createIfMissing: false) else {
      throw HarnessAdapterError.ioFailure("adapters ルートが不在です")
    }
    defer { Darwin.close(rootFD) }
    let stagingFD = try openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    defer { Darwin.close(stagingFD) }
    let kindFD = try openOrCreateSubdir(parentFD: rootFD, name: kind.rawValue)
    defer { Darwin.close(kindFD) }
    let versionsFD = try openOrCreateSubdir(parentFD: kindFD, name: versionsDirectoryName)
    defer { Darwin.close(versionsFD) }

    let newGeneration = UUID().uuidString
    do {
      let jobFD = try openExistingSubdir(parentFD: stagingFD, name: job.jobName)
      defer { Darwin.close(jobFD) }
      try placeExclusiveGeneration(jobFD: jobFD, versionsFD: versionsFD, generation: newGeneration)
    }

    let placed: (evictedTrash: String?, pointerID: HarnessAdapterPathValidator.DirectoryID)
    do {
      placed = try replaceCurrentPointerAtomic(
        in: kindFD, stagingFD: stagingFD, kind: kind, generation: newGeneration)
    } catch {
      try? removeTreeRelative(parentFD: versionsFD, name: newGeneration, checkCancellation: false)
      throw error
    }
    // ポインタ置換済みのため、事後正規化が失敗しても参照先となる newGeneration は削除しない。
    try normalizePlacedCurrentPointerCase(in: kindFD, expectedID: placed.pointerID)

    // ここから先は新世代確定済みのため、キャンセル検査も throw も行わない。
    if let evictedCurrentTrash = placed.evictedTrash {
      removeTreeBestEffort(
        parentFD: stagingFD, name: evictedCurrentTrash,
        context: "remove evicted current.json directory for \(kind.rawValue)")
    }
    removeTreeBestEffort(
      parentFD: stagingFD, name: job.jobName, context: "remove staging job \(job.jobName)")
    cleanupUnexpectedKindEntriesBestEffort(
      kindFD: kindFD,
      versionsFD: versionsFD,
      stagingFD: stagingFD,
      kind: kind,
      currentPointerID: placed.pointerID
    )

    let inUse = await MainActor.run { isKindInUse(kind) }
    if !inUse {
      pruneOtherGenerationsBestEffort(
        versionsFD: versionsFD, stagingFD: stagingFD, kind: kind, keeping: newGeneration)
    }
  }

  static func uninstall(
    kind: HarnessAgentKind,
    in root: RootLocation,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard let rootFD = try openAdaptersRoot(root, createIfMissing: false) else { return false }
    defer { Darwin.close(rootFD) }
    try assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)

    guard let kindFD = try openOptionalKindDir(rootFD: rootFD, kind: kind) else {
      cleanupOrphanStaging(for: kind, inRootFD: rootFD)
      return false
    }
    var kindFDClosed = false
    defer { if !kindFDClosed { Darwin.close(kindFD) } }
    let versionsID = try assertOptionalRealSubdir(
      parentFD: kindFD, name: versionsDirectoryName,
      label: "\(kind.rawValue)/\(versionsDirectoryName)")

    var stagingFD: Int32 = -1
    defer { if stagingFD >= 0 { Darwin.close(stagingFD) } }

    let currentRemoval = try removeCurrentPointer(
      kindFD: kindFD, rootFD: rootFD, stagingFD: &stagingFD, kind: kind)
    let remaining = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD)
    let partitioned = try partitionKindEntries(remaining, in: kindFD, versionsID: versionsID)
    let state = UninstallState(
      kind: kind,
      hadCurrent: currentRemoval.hadCurrent,
      evictedCurrentTrash: currentRemoval.evictedTrash,
      unexpected: partitioned.unexpected,
      versionsID: versionsID
    )

    let inUse = await MainActor.run { isKindInUse(kind) }
    if !inUse {
      Darwin.close(kindFD)
      kindFDClosed = true
      return try finishInactiveUninstall(rootFD: rootFD, stagingFD: &stagingFD, state: state)
    }

    try removeUnexpectedEntriesStrictly(
      kindFD: kindFD, rootFD: rootFD, stagingFD: &stagingFD, state: state)
    unlinkTempFilesBestEffort(partitioned.tempFiles, in: kindFD, kind: kind)
    if partitioned.hasRegularDSStore {
      unlinkDSStoreBestEffort(in: kindFD, kind: kind)
    }
    cleanupOrphanStaging(for: kind, inRootFD: rootFD)
    return state.hadCurrent || !state.unexpected.isEmpty
  }
}

private extension HarnessAdapterPersistence {
  struct UninstallState {
    let kind: HarnessAgentKind
    let hadCurrent: Bool
    let evictedCurrentTrash: String?
    let unexpected: [String]
    let versionsID: HarnessAdapterPathValidator.DirectoryID?
  }

  struct PartitionedKindEntries {
    let unexpected: [String]
    let tempFiles: [String]
    let hasRegularDSStore: Bool
  }

  static func partitionKindEntries(
    _ names: [String],
    in kindFD: Int32,
    versionsID: HarnessAdapterPathValidator.DirectoryID?
  ) throws -> PartitionedKindEntries {
    var unexpected: [String] = []
    var tempFiles: [String] = []
    var hasRegularDSStore = false
    for name in names {
      if name.utf8.elementsEqual(currentPointerFileName.utf8)
        || name.utf8.elementsEqual(versionsDirectoryName.utf8)
      {
        continue
      }
      if isCurrentTempFile(name) {
        tempFiles.append(name)
        continue
      }
      if name.utf8.elementsEqual(dsStoreFileName.utf8) {
        switch inspectDSStore(in: kindFD) {
        case .regularFile: hasRegularDSStore = true
        case .absent: break
        case .disallowed: unexpected.append(name)
        case .ioFailure(let detail): throw HarnessAdapterError.ioFailure(detail)
        }
        continue
      }
      if let versionsID, isSameDirectoryEntry(name, in: kindFD, expectedID: versionsID) {
        continue
      }
      unexpected.append(name)
    }
    return PartitionedKindEntries(
      unexpected: unexpected, tempFiles: tempFiles, hasRegularDSStore: hasRegularDSStore)
  }

  static func isSameDirectoryEntry(
    _ name: String,
    in dirFD: Int32,
    expectedID: HarnessAdapterPathValidator.DirectoryID
  ) -> Bool {
    var st = stat()
    guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
    return HarnessAdapterPathValidator.DirectoryID(st) == expectedID
  }

  static func removeCurrentPointer(
    kindFD: Int32,
    rootFD: Int32,
    stagingFD: inout Int32,
    kind: HarnessAgentKind
  ) throws -> (hadCurrent: Bool, evictedTrash: String?) {
    var st = stat()
    if fstatat(kindFD, currentPointerFileName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return (false, nil) }
      throw HarnessAdapterError.ioFailure(
        "current.json の確認に失敗しました（\(String(cString: strerror(errno)))）")
    }
    if (st.st_mode & S_IFMT) == S_IFDIR {
      let sfd = try ensureStagingFD(rootFD: rootFD, stagingFD: &stagingFD)
      let trash = try evictDirectoryCurrentPointerIfNeeded(
        kindFD: kindFD, stagingFD: sfd, kind: kind)
      return (true, trash)
    }
    if unlinkat(kindFD, currentPointerFileName, 0) != 0, errno != ENOENT {
      throw HarnessAdapterError.ioFailure(
        "current.json の削除に失敗しました（\(String(cString: strerror(errno)))）")
    }
    return (true, nil)
  }

  static func finishInactiveUninstall(
    rootFD: Int32,
    stagingFD: inout Int32,
    state: UninstallState
  ) throws -> Bool {
    let kind = state.kind
    let sfd = try ensureStagingFD(rootFD: rootFD, stagingFD: &stagingFD)
    let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
    if renameat(rootFD, kind.rawValue, sfd, trashName) != 0 {
      let err = HarnessAdapterError.ioFailure(
        "\(kind.rawValue) の退避に失敗しました（\(String(cString: strerror(errno)))）")
      if !state.unexpected.isEmpty { throw err }
      NSLog("%@", "[harness] failed to evict adapter directory \(kind.rawValue): \(err)")
      if let evicted = state.evictedCurrentTrash {
        removeTreeBestEffort(
          parentFD: sfd, name: evicted, context: "remove evicted current.json for \(kind.rawValue)")
      }
      return state.hadCurrent
    }

    removeTreeBestEffort(
      parentFD: sfd, name: trashName,
      context: "remove evicted adapter directory for \(kind.rawValue)")
    if let evicted = state.evictedCurrentTrash {
      removeTreeBestEffort(
        parentFD: sfd, name: evicted, context: "remove evicted current.json for \(kind.rawValue)")
    }
    let excluded = Set([trashName, state.evictedCurrentTrash].compactMap { $0 })
    cleanupOrphanStaging(for: kind, inStagingFD: sfd, excluding: excluded)
    return state.hadCurrent || !state.unexpected.isEmpty
  }

  static func removeUnexpectedEntriesStrictly(
    kindFD: Int32,
    rootFD: Int32,
    stagingFD: inout Int32,
    state: UninstallState
  ) throws {
    let kind = state.kind
    var trashes = state.evictedCurrentTrash.map { [$0] } ?? []
    for name in state.unexpected {
      let safe = HarnessTextSanitizer.sanitizeTitle(name)
      var st = stat()
      if fstatat(kindFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { continue }
        throw HarnessAdapterError.ioFailure(
          "異常エントリ \(safe) の確認に失敗しました（\(String(cString: strerror(errno)))）")
      }
      if let versionsID = state.versionsID,
        HarnessAdapterPathValidator.DirectoryID(st) == versionsID
      {
        continue
      }
      if (st.st_mode & S_IFMT) == S_IFDIR {
        let sfd = try ensureStagingFD(rootFD: rootFD, stagingFD: &stagingFD)
        let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
        guard renameat(kindFD, name, sfd, trashName) == 0 else {
          throw HarnessAdapterError.ioFailure(
            "異常ディレクトリ \(safe) の退避に失敗しました（\(String(cString: strerror(errno)))）")
        }
        trashes.append(trashName)
      } else if unlinkat(kindFD, name, 0) != 0, errno != ENOENT {
        throw HarnessAdapterError.ioFailure(
          "異常ファイル \(safe) の削除に失敗しました（\(String(cString: strerror(errno)))）")
      }
    }
    if stagingFD >= 0 {
      for trash in trashes {
        removeTreeBestEffort(
          parentFD: stagingFD, name: trash,
          context: "remove evicted unexpected entry for \(kind.rawValue)")
      }
    }
  }

  static func ensureStagingFD(rootFD: Int32, stagingFD: inout Int32) throws -> Int32 {
    if stagingFD < 0 {
      stagingFD = try openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    }
    return stagingFD
  }
}
