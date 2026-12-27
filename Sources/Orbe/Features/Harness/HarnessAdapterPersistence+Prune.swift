import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private struct PrunePlan {
    let activeGeneration: String?
    let hasVersions: Bool
    let stale: [String]
  }

  private enum PrunePhase1 {
    case skip
    case noKind
    case plan(PrunePlan)
  }

  private struct PrunePhase2 {
    let trashes: [String]
    let shouldCleanupStaging: Bool
  }

  static func pruneUnusedGenerations(
    for kind: HarnessAgentKind,
    in root: RootLocation,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool
  ) async {
    guard !Task.isCancelled else { return }
    let phase1 = withReadLock(for: kind) {
      prunePhase1(for: kind, in: root)
    }
    let plan: PrunePlan
    switch phase1 {
    case .skip:
      return
    case .noKind:
      cleanupOrphanStaging(for: kind, in: root, checkCancellation: true)
      return
    case .plan(let inspected):
      plan = inspected
    }

    let needsUsageCheck = !plan.stale.isEmpty || plan.activeGeneration == nil
    if needsUsageCheck {
      let inUse = await MainActor.run { isKindInUse(kind) }
      if inUse || Task.isCancelled { return }
    }

    let phase2 = withWriteLock(for: kind) {
      prunePhase2(for: kind, in: root, checkedNotInUse: needsUsageCheck)
    }
    removePrunedTrashes(phase2.trashes, for: kind, in: root)
    if phase2.shouldCleanupStaging, !Task.isCancelled {
      cleanupOrphanStaging(for: kind, in: root, checkCancellation: true)
    }
  }

  private static func prunePhase1(
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) -> PrunePhase1 {
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else {
      return .skip
    }
    defer { Darwin.close(rootFD) }
    guard let realRoot = HarnessPOSIXConfinement.resolvedPath(forFD: rootFD) else { return .skip }
    do {
      try assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)
    } catch {
      NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
      return .skip
    }

    let kindFD: Int32
    do {
      guard let opened = try openOptionalKindDir(rootFD: rootFD, kind: kind) else {
        return .noKind
      }
      kindFD = opened
    } catch {
      NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
      return .skip
    }
    defer { Darwin.close(kindFD) }

    guard let plan = inspectPrunePlan(kindFD: kindFD, realRoot: realRoot, kind: kind) else {
      return .skip
    }
    return .plan(plan)
  }

  private static func prunePhase2(
    for kind: HarnessAgentKind,
    in root: RootLocation,
    checkedNotInUse: Bool
  ) -> PrunePhase2 {
    guard !Task.isCancelled,
      let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil
    else { return PrunePhase2(trashes: [], shouldCleanupStaging: false) }
    defer { Darwin.close(rootFD) }
    guard let realRoot = HarnessPOSIXConfinement.resolvedPath(forFD: rootFD) else {
      return PrunePhase2(trashes: [], shouldCleanupStaging: false)
    }
    do {
      try assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)
    } catch {
      return PrunePhase2(trashes: [], shouldCleanupStaging: false)
    }
    guard let kindFD = (try? openOptionalKindDir(rootFD: rootFD, kind: kind)) ?? nil else {
      return PrunePhase2(trashes: [], shouldCleanupStaging: true)
    }
    defer { Darwin.close(kindFD) }
    guard let plan = inspectPrunePlan(kindFD: kindFD, realRoot: realRoot, kind: kind) else {
      return PrunePhase2(trashes: [], shouldCleanupStaging: false)
    }

    var trashes: [String] = []
    if checkedNotInUse, !plan.stale.isEmpty {
      trashes = evictStaleGenerationsToStaging(
        plan.stale, kindFD: kindFD, rootFD: rootFD, kind: kind)
    }
    guard !Task.isCancelled else {
      return PrunePhase2(trashes: trashes, shouldCleanupStaging: false)
    }
    unlinkKindJunkBestEffort(in: kindFD, kind: kind)
    if checkedNotInUse, plan.activeGeneration == nil, !Task.isCancelled {
      if plan.hasVersions { _ = unlinkat(kindFD, versionsDirectoryName, AT_REMOVEDIR) }
      _ = unlinkat(rootFD, kind.rawValue, AT_REMOVEDIR)
    }
    return PrunePhase2(trashes: trashes, shouldCleanupStaging: true)
  }

  private static func unlinkKindJunkBestEffort(in kindFD: Int32, kind: HarnessAgentKind) {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD) else {
      return
    }
    unlinkTempFilesBestEffort(names.filter(isCurrentTempFile), in: kindFD, kind: kind)
    if names.contains(where: { $0.utf8.elementsEqual(dsStoreFileName.utf8) }),
      case .regularFile = inspectDSStore(in: kindFD)
    {
      unlinkDSStoreBestEffort(in: kindFD, kind: kind)
    }
  }

  private static func inspectPrunePlan(
    kindFD: Int32, realRoot: String, kind: HarnessAgentKind
  ) -> PrunePlan? {
    let versionsFD: Int32?
    do {
      versionsFD = try openOptionalVersionsDir(kindFD: kindFD, kind: kind)
    } catch {
      NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
      return nil
    }
    defer { if let versionsFD { Darwin.close(versionsFD) } }

    switch readCurrentPointer(in: kindFD, kind: kind) {
    case .invalid(let error):
      NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
      return nil
    case .absent:
      switch classifyAbsentCurrentPointer(kindFD: kindFD, kind: kind) {
      case .notInstalled:
        return buildPrunePlan(versionsFD: versionsFD, activeGeneration: nil)
      case .retry:
        NSLog("%@", "[harness] skip prune for \(kind.rawValue): current.json appeared concurrently")
        return nil
      case .corrupt(let error):
        NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
        return nil
      }
    case .present(let pointer):
      guard let versionsFD else {
        NSLog("%@", "[harness] skip prune for \(kind.rawValue): versions directory missing")
        return nil
      }
      if let entryError = validateAllowedKindEntries(in: kindFD, kind: kind) {
        NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(entryError)")
        return nil
      }
      do {
        _ = try verifyGeneration(
          in: versionsFD, realRoot: realRoot, kind: kind, generation: pointer.generation)
      } catch {
        NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
        return nil
      }
      return buildPrunePlan(versionsFD: versionsFD, activeGeneration: pointer.generation)
    }
  }

  private static func buildPrunePlan(versionsFD: Int32?, activeGeneration: String?) -> PrunePlan? {
    guard let versionsFD else {
      return PrunePlan(activeGeneration: activeGeneration, hasVersions: false, stale: [])
    }
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: versionsFD) else {
      return nil
    }
    let stale = names.filter { name in
      activeGeneration.map { !name.utf8.elementsEqual($0.utf8) } ?? true
    }
    return PrunePlan(activeGeneration: activeGeneration, hasVersions: true, stale: stale)
  }

  private static func evictStaleGenerationsToStaging(
    _ stale: [String],
    kindFD: Int32,
    rootFD: Int32,
    kind: HarnessAgentKind
  ) -> [String] {
    guard let versionsFD = (try? openOptionalVersionsDir(kindFD: kindFD, kind: kind)) ?? nil else {
      return []
    }
    defer { Darwin.close(versionsFD) }
    guard let stagingFD = try? openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return [] }
    defer { Darwin.close(stagingFD) }

    var trashes: [String] = []
    for name in stale {
      if Task.isCancelled { break }
      if let trash = evictToStagingBestEffort(
        parentFD: versionsFD, name: name, stagingFD: stagingFD, kind: kind,
        label: "stale generation")
      {
        trashes.append(trash)
      }
    }
    return trashes
  }

  private static func removePrunedTrashes(
    _ trashes: [String],
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) {
    guard !trashes.isEmpty else { return }
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    for trash in trashes {
      if Task.isCancelled { return }
      do {
        try removeTreeRelative(parentFD: stagingFD, name: trash, checkCancellation: true)
      } catch HarnessAdapterError.cancelled {
        return
      } catch {
        NSLog("%@", "[harness] failed to remove stale generation for \(kind.rawValue): \(error)")
      }
    }
  }
}
