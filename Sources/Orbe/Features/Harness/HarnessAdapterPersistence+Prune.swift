import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private struct PrunePlan {
    let activeGeneration: String?
    let hasVersions: Bool
    let stale: [String]
  }

  static func pruneUnusedGenerations(
    for kind: HarnessAgentKind,
    in root: RootLocation,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool
  ) async {
    guard !Task.isCancelled,
      let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil
    else { return }
    defer { Darwin.close(rootFD) }
    guard let realRoot = HarnessAdapterPathValidator.canonicalPath(ofFD: rootFD) else { return }
    do {
      try assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)
    } catch {
      NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
      return
    }

    let kindFD: Int32
    do {
      guard let opened = try openOptionalKindDir(rootFD: rootFD, kind: kind) else {
        cleanupOrphanStaging(for: kind, inRootFD: rootFD, checkCancellation: true)
        return
      }
      kindFD = opened
    } catch {
      NSLog("%@", "[harness] skip prune for \(kind.rawValue): \(error)")
      return
    }
    defer { Darwin.close(kindFD) }

    guard let plan = inspectPrunePlan(kindFD: kindFD, realRoot: realRoot, kind: kind) else {
      return
    }
    if !plan.stale.isEmpty || plan.activeGeneration == nil {
      let inUse = await MainActor.run { isKindInUse(kind) }
      if inUse || Task.isCancelled { return }
    }
    finishPrune(plan: plan, kindFD: kindFD, rootFD: rootFD, kind: kind)
  }

  private static func finishPrune(
    plan: PrunePlan,
    kindFD: Int32,
    rootFD: Int32,
    kind: HarnessAgentKind
  ) {
    if !plan.stale.isEmpty {
      evictStaleGenerations(plan.stale, kindFD: kindFD, rootFD: rootFD, kind: kind)
    }
    guard !Task.isCancelled else { return }
    if let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD) {
      unlinkTempFilesBestEffort(names.filter(isCurrentTempFile), in: kindFD, kind: kind)
      if names.contains(where: { $0.utf8.elementsEqual(dsStoreFileName.utf8) }),
        case .regularFile = inspectDSStore(in: kindFD)
      {
        unlinkDSStoreBestEffort(in: kindFD, kind: kind)
      }
    }
    cleanupOrphanStaging(for: kind, inRootFD: rootFD, checkCancellation: true)
    if plan.activeGeneration == nil, !Task.isCancelled {
      if plan.hasVersions { _ = unlinkat(kindFD, versionsDirectoryName, AT_REMOVEDIR) }
      _ = unlinkat(rootFD, kind.rawValue, AT_REMOVEDIR)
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
      if let entryError = validateAllowedKindEntries(
        in: kindFD, allowCurrentPointer: true, kind: kind)
      {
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

  private static func evictStaleGenerations(
    _ stale: [String],
    kindFD: Int32,
    rootFD: Int32,
    kind: HarnessAgentKind
  ) {
    guard let versionsFD = (try? openOptionalVersionsDir(kindFD: kindFD, kind: kind)) ?? nil else {
      return
    }
    defer { Darwin.close(versionsFD) }
    guard let stagingFD = try? openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }

    for name in stale {
      if Task.isCancelled { return }
      let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
      guard renameat(versionsFD, name, stagingFD, trashName) == 0 else {
        let msg = String(cString: strerror(errno))
        NSLog("%@", "[harness] failed to evict stale generation for \(kind.rawValue): \(msg)")
        continue
      }
      do {
        try removeTreeRelative(parentFD: stagingFD, name: trashName, checkCancellation: true)
      } catch HarnessAdapterError.cancelled {
        return
      } catch {
        NSLog("%@", "[harness] failed to remove stale generation for \(kind.rawValue): \(error)")
      }
    }
  }
}
