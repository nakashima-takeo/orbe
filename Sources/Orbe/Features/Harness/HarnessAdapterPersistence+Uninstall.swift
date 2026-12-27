import Darwin
import Foundation

extension HarnessAdapterPersistence {
  static func uninstall(
    kind: HarnessAgentKind,
    in root: RootLocation,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool
  ) async throws -> Bool {
    try Task.checkCancellation()
    let phase1 = try withWriteLock(for: kind) {
      try uninstallPhase1(kind: kind, in: root)
    }
    switch phase1 {
    case .noRoot:
      return false
    case .noKind:
      cleanupOrphanStaging(for: kind, in: root)
      return false
    case .ready(let state, let partitioned):
      let inUse = await MainActor.run { isKindInUse(kind) }
      if !inUse {
        let outcome = try withWriteLock(for: kind) {
          try evictInactiveUninstallPhase2(state: state, in: root)
        }
        removeTrashesBestEffort(
          outcome.trashes, in: root,
          context: "remove evicted adapter directory for \(kind.rawValue)")
        if outcome.cleanupOrphanStaging {
          cleanupOrphanStaging(for: kind, in: root, excluding: Set(outcome.trashes))
        }
        return outcome.removed
      }
      var evictedTrashes: [String] = []
      do {
        try withWriteLock(for: kind) {
          try evictActiveUninstallPhase2(
            state: state, partitioned: partitioned, in: root, evictedTrashes: &evictedTrashes)
        }
      } catch {
        removeTrashesBestEffort(
          evictedTrashes, in: root,
          context: "remove evicted unexpected entry for \(kind.rawValue)")
        throw error
      }
      removeTrashesBestEffort(
        evictedTrashes, in: root,
        context: "remove evicted unexpected entry for \(kind.rawValue)")
      cleanupOrphanStaging(for: kind, in: root)
      return state.hadCurrent || !state.unexpected.isEmpty
    }
  }
}

private extension HarnessAdapterPersistence {
  enum UninstallPhase1 {
    case noRoot
    case noKind
    case ready(UninstallState, PartitionedKindEntries)
  }

  struct InactiveUninstallOutcome {
    let removed: Bool
    let trashes: [String]
    let cleanupOrphanStaging: Bool
  }

  struct UninstallState {
    let kind: HarnessAgentKind
    let hadCurrent: Bool
    let evictedCurrentTrash: String?
    let unexpected: [String]
    let versionsID: HarnessPOSIXFileID?
  }

  struct PartitionedKindEntries {
    let unexpected: [String]
    let tempFiles: [String]
    let hasRegularDSStore: Bool
  }

  static func uninstallPhase1(
    kind: HarnessAgentKind,
    in root: RootLocation
  ) throws -> UninstallPhase1 {
    guard let rootFD = try openAdaptersRoot(root, createIfMissing: false) else { return .noRoot }
    defer { Darwin.close(rootFD) }
    try assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)

    guard let kindFD = try openOptionalKindDir(rootFD: rootFD, kind: kind) else { return .noKind }
    defer { Darwin.close(kindFD) }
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
    return .ready(state, partitioned)
  }

  static func evictInactiveUninstallPhase2(
    state: UninstallState,
    in root: RootLocation
  ) throws -> InactiveUninstallOutcome {
    let kind = state.kind
    let evicted = state.evictedCurrentTrash.map { [$0] } ?? []
    guard let rootFD = try openAdaptersRoot(root, createIfMissing: false) else {
      return InactiveUninstallOutcome(
        removed: state.hadCurrent || !state.unexpected.isEmpty, trashes: evicted,
        cleanupOrphanStaging: false)
    }
    defer { Darwin.close(rootFD) }
    try assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)
    guard let kindFD = try openOptionalKindDir(rootFD: rootFD, kind: kind) else {
      return InactiveUninstallOutcome(
        removed: state.hadCurrent || !state.unexpected.isEmpty, trashes: evicted,
        cleanupOrphanStaging: true)
    }
    do {
      defer { Darwin.close(kindFD) }
      try assertOptionalRealSubdir(
        parentFD: kindFD, name: versionsDirectoryName,
        label: "\(kind.rawValue)/\(versionsDirectoryName)")
    }
    let stagingFD = try openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    defer { Darwin.close(stagingFD) }

    let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
    if renameat(rootFD, kind.rawValue, stagingFD, trashName) != 0 {
      if errno == ENOENT {
        return InactiveUninstallOutcome(
          removed: state.hadCurrent || !state.unexpected.isEmpty, trashes: evicted,
          cleanupOrphanStaging: true)
      }
      let err = HarnessAdapterError.ioFailure(
        "\(kind.rawValue) の退避に失敗しました（\(String(cString: strerror(errno)))）")
      if !state.unexpected.isEmpty { throw err }
      NSLog("%@", "[harness] failed to evict adapter directory \(kind.rawValue): \(err)")
      return InactiveUninstallOutcome(
        removed: state.hadCurrent, trashes: evicted, cleanupOrphanStaging: false)
    }
    return InactiveUninstallOutcome(
      removed: state.hadCurrent || !state.unexpected.isEmpty,
      trashes: [trashName] + evicted,
      cleanupOrphanStaging: true
    )
  }

  static func evictActiveUninstallPhase2(
    state: UninstallState,
    partitioned: PartitionedKindEntries,
    in root: RootLocation,
    evictedTrashes: inout [String]
  ) throws {
    let kind = state.kind
    if let evicted = state.evictedCurrentTrash {
      evictedTrashes.append(evicted)
    }
    guard let rootFD = try openAdaptersRoot(root, createIfMissing: false) else { return }
    defer { Darwin.close(rootFD) }
    guard let kindFD = try openOptionalKindDir(rootFD: rootFD, kind: kind) else { return }
    defer { Darwin.close(kindFD) }
    var stagingFD: Int32 = -1
    defer { if stagingFD >= 0 { Darwin.close(stagingFD) } }

    try evictUnexpectedEntriesStrictly(
      kindFD: kindFD, rootFD: rootFD, stagingFD: &stagingFD, state: state,
      trashes: &evictedTrashes)
    unlinkTempFilesBestEffort(partitioned.tempFiles, in: kindFD, kind: kind)
    if partitioned.hasRegularDSStore {
      unlinkDSStoreBestEffort(in: kindFD, kind: kind)
    }
  }

  static func partitionKindEntries(
    _ names: [String],
    in kindFD: Int32,
    versionsID: HarnessPOSIXFileID?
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
    expectedID: HarnessPOSIXFileID
  ) -> Bool {
    var st = stat()
    guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
    return HarnessPOSIXFileID(st) == expectedID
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

  static func evictUnexpectedEntriesStrictly(
    kindFD: Int32,
    rootFD: Int32,
    stagingFD: inout Int32,
    state: UninstallState,
    trashes: inout [String]
  ) throws {
    let kind = state.kind
    for name in state.unexpected {
      let safe = HarnessTextSanitizer.sanitizeTitle(name)
      var st = stat()
      if fstatat(kindFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { continue }
        throw HarnessAdapterError.ioFailure(
          "異常エントリ \(safe) の確認に失敗しました（\(String(cString: strerror(errno)))）")
      }
      if let versionsID = state.versionsID, HarnessPOSIXFileID(st) == versionsID {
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
  }

  static func ensureStagingFD(rootFD: Int32, stagingFD: inout Int32) throws -> Int32 {
    if stagingFD < 0 {
      stagingFD = try openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    }
    return stagingFD
  }
}
