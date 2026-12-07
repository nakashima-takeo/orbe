import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private struct RemovalFrame {
    let components: [String]
    let entered: Bool
  }

  private struct PrunePlan {
    let activeGeneration: String?
    let hasVersions: Bool
    let stale: [String]
  }

  static func removeStagingJob(_ job: StagingJob, in root: RootLocation) {
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    removeTreeBestEffort(
      parentFD: stagingFD, name: job.jobName, context: "cleanup staging job \(job.jobName)")
  }

  static func cleanupOrphanStaging(
    for kind: HarnessAgentKind,
    in root: RootLocation,
    excluding activeJobName: String? = nil
  ) {
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else { return }
    defer { Darwin.close(rootFD) }
    let excluded = activeJobName.map { Set([$0]) } ?? []
    cleanupOrphanStaging(for: kind, inRootFD: rootFD, excluding: excluded)
  }

  static func cleanupOrphanStaging(
    for kind: HarnessAgentKind,
    inRootFD rootFD: Int32,
    excluding: Set<String> = [],
    checkCancellation: Bool = false
  ) {
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    cleanupOrphanStaging(
      for: kind, inStagingFD: stagingFD, excluding: excluding, checkCancellation: checkCancellation)
  }

  static func cleanupOrphanStaging(
    for kind: HarnessAgentKind,
    inStagingFD stagingFD: Int32,
    excluding: Set<String> = [],
    checkCancellation: Bool = false
  ) {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: stagingFD) else {
      return
    }
    let jobPrefix = "\(kind.rawValue)-"
    let trashPrefix = "trash-\(kind.rawValue)-"
    for name in names where !excluding.contains(name) {
      if checkCancellation, Task.isCancelled { return }
      guard name.hasPrefix(jobPrefix) || name.hasPrefix(trashPrefix) else { continue }
      do {
        try removeTreeRelative(
          parentFD: stagingFD, name: name, checkCancellation: checkCancellation)
      } catch HarnessAdapterError.cancelled {
        return
      } catch {
        NSLog("%@", "[harness] failed to remove orphan staging \(name): \(error)")
      }
    }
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
    guard let realRoot = HarnessAdapterPathValidator.canonicalPath(ofFD: rootFD),
      (try? assertOptionalRealSubdir(parentFD: rootFD, name: stagingDirectoryName)) != nil
    else { return }

    let kindFD = openat(rootFD, kind.rawValue, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if kindFD < 0 {
      if errno == ENOENT {
        cleanupOrphanStaging(for: kind, inRootFD: rootFD, checkCancellation: true)
      }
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
    }
    cleanupOrphanStaging(for: kind, inRootFD: rootFD, checkCancellation: true)
    if plan.activeGeneration == nil, !Task.isCancelled {
      if plan.hasVersions { _ = unlinkat(kindFD, versionsDirectoryName, AT_REMOVEDIR) }
      _ = unlinkat(rootFD, kind.rawValue, AT_REMOVEDIR)
    }
  }

  /// 明示 post-order スタック＋1 要素 `openat` リレーにより、同時保持 FD O(1) で安全に再帰削除する。
  static func removeTreeRelative(
    parentFD: Int32,
    name: String,
    checkCancellation: Bool = false
  ) throws {
    if checkCancellation, Task.isCancelled { throw HarnessAdapterError.cancelled }
    let safeName = HarnessTextSanitizer.sanitizeTitle(name)
    var st = stat()
    if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return }
      throw HarnessAdapterError.ioFailure(
        "削除対象 \(safeName) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    if (st.st_mode & S_IFMT) != S_IFDIR {
      if unlinkat(parentFD, name, 0) != 0, errno != ENOENT {
        throw HarnessAdapterError.ioFailure(
          "ファイル \(safeName) の削除に失敗しました（\(String(cString: strerror(errno)))）")
      }
      return
    }

    guard let rootDirFD = try openDirRecoveringPermission(parentFD: parentFD, name: name) else {
      return
    }
    do {
      try drainDirectoryTree(rootDirFD: rootDirFD, checkCancellation: checkCancellation)
      Darwin.close(rootDirFD)
    } catch {
      Darwin.close(rootDirFD)
      throw error
    }
    if unlinkat(parentFD, name, AT_REMOVEDIR) != 0, errno != ENOENT {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(safeName) の削除に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }

  static func cleanupUnexpectedKindEntriesBestEffort(
    kindFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind
  ) {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD) else {
      return
    }
    for name in names where name != currentPointerFileName && name != versionsDirectoryName {
      var st = stat()
      guard fstatat(kindFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
      if (st.st_mode & S_IFMT) == S_IFDIR {
        evictAndRemoveBestEffort(
          parentFD: kindFD, name: name, stagingFD: stagingFD, kind: kind, label: "leftover dir")
      } else if unlinkat(kindFD, name, 0) != 0, errno != ENOENT {
        let msg = String(cString: strerror(errno))
        NSLog("%@", "[harness] failed to remove leftover file for \(kind.rawValue): \(msg)")
      }
    }
  }

  static func pruneOtherGenerationsBestEffort(
    versionsFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    keeping activeGeneration: String
  ) {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: versionsFD) else {
      return
    }
    for name in names where !name.utf8.elementsEqual(activeGeneration.utf8) {
      evictAndRemoveBestEffort(
        parentFD: versionsFD, name: name, stagingFD: stagingFD, kind: kind, label: "old generation")
    }
  }

  static func unlinkTempFilesBestEffort(
    _ files: [String],
    in kindFD: Int32,
    kind: HarnessAgentKind
  ) {
    for file in files where unlinkat(kindFD, file, 0) != 0 && errno != ENOENT {
      let msg = String(cString: strerror(errno))
      NSLog("%@", "[harness] failed to unlink temp pointer for \(kind.rawValue): \(msg)")
    }
  }

  static func removeTreeBestEffort(parentFD: Int32, name: String, context: String) {
    do {
      try removeTreeRelative(parentFD: parentFD, name: name, checkCancellation: false)
    } catch {
      NSLog("%@", "[harness] failed to \(context): \(error)")
    }
  }

  private static func evictAndRemoveBestEffort(
    parentFD: Int32,
    name: String,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    label: String
  ) {
    let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
    guard renameat(parentFD, name, stagingFD, trashName) == 0 else {
      let msg = String(cString: strerror(errno))
      NSLog("%@", "[harness] failed to evict \(label) for \(kind.rawValue): \(msg)")
      return
    }
    removeTreeBestEffort(
      parentFD: stagingFD, name: trashName, context: "remove \(label) for \(kind.rawValue)")
  }

  private static func inspectPrunePlan(
    kindFD: Int32, realRoot: String, kind: HarnessAgentKind
  ) -> PrunePlan? {
    let versionsFD = openat(kindFD, versionsDirectoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if versionsFD < 0, errno != ENOENT { return nil }
    defer { if versionsFD >= 0 { Darwin.close(versionsFD) } }

    switch readCurrentPointer(in: kindFD, kind: kind) {
    case .invalid:
      return nil
    case .absent:
      guard case .notInstalled = classifyAbsentCurrentPointer(kindFD: kindFD, kind: kind) else {
        return nil
      }
      return buildPrunePlan(versionsFD: versionsFD, activeGeneration: nil)
    case .present(let pointer):
      guard versionsFD >= 0,
        hasOnlyAllowedKindEntries(in: kindFD, allowCurrentPointer: true),
        (try? verifyGeneration(
          in: versionsFD, realRoot: realRoot, kind: kind, generation: pointer.generation)) != nil
      else { return nil }
      return buildPrunePlan(versionsFD: versionsFD, activeGeneration: pointer.generation)
    }
  }

  private static func buildPrunePlan(versionsFD: Int32, activeGeneration: String?) -> PrunePlan? {
    guard versionsFD >= 0 else {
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
    let versionsFD = openat(kindFD, versionsDirectoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard versionsFD >= 0 else { return }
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

  private static func openDirRecoveringPermission(parentFD: Int32, name: String) throws -> Int32? {
    var fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if fd < 0, errno == EACCES {
      _ = fchmodat(parentFD, name, 0o700, AT_SYMLINK_NOFOLLOW)
      fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    }
    guard fd >= 0 else {
      if errno == ENOENT { return nil }
      let safe = HarnessTextSanitizer.sanitizeTitle(name)
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(safe) を開けません（\(String(cString: strerror(errno)))）")
    }
    return fd
  }

  private static func drainDirectoryTree(rootDirFD: Int32, checkCancellation: Bool) throws {
    var stack = [RemovalFrame(components: [], entered: false)]
    while let frame = stack.popLast() {
      if checkCancellation, Task.isCancelled { throw HarnessAdapterError.cancelled }
      if frame.entered {
        try removeEmptyRelativeDir(rootDirFD: rootDirFD, components: frame.components)
        continue
      }
      guard
        let subdirs = try unlinkFilesAndCollectSubdirs(
          rootDirFD: rootDirFD, components: frame.components, checkCancellation: checkCancellation)
      else { continue }
      if !frame.components.isEmpty {
        stack.append(RemovalFrame(components: frame.components, entered: true))
      }
      for sub in subdirs {
        stack.append(RemovalFrame(components: frame.components + [sub], entered: false))
      }
    }
  }

  private static func unlinkFilesAndCollectSubdirs(
    rootDirFD: Int32,
    components: [String],
    checkCancellation: Bool
  ) throws -> [String]? {
    let dirFD: Int32
    do {
      dirFD = try HarnessAdapterPathValidator.openRelativeDirectory(
        rootFD: rootDirFD, components: components[...], recoverPermission: true)
    } catch HarnessAdapterPathValidator.PathResolutionError.entryNotFound {
      return nil
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw HarnessAdapterError.ioFailure(error.reason)
    }
    defer { Darwin.close(dirFD) }

    _ = fchmod(dirFD, 0o700)
    let children = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: dirFD)
    var subdirs: [String] = []
    for child in children {
      if checkCancellation, Task.isCancelled { throw HarnessAdapterError.cancelled }
      let safe = HarnessTextSanitizer.sanitizeTitle(child)
      var st = stat()
      if fstatat(dirFD, child, &st, AT_SYMLINK_NOFOLLOW) != 0 {
        if errno == ENOENT { continue }
        throw HarnessAdapterError.ioFailure(
          "削除対象 \(safe) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
      }
      if (st.st_mode & S_IFMT) == S_IFDIR {
        subdirs.append(child)
      } else if unlinkat(dirFD, child, 0) != 0, errno != ENOENT {
        throw HarnessAdapterError.ioFailure(
          "ファイル \(safe) の削除に失敗しました（\(String(cString: strerror(errno)))）")
      }
    }
    return subdirs
  }

  private static func removeEmptyRelativeDir(rootDirFD: Int32, components: [String]) throws {
    guard let leaf = components.last else { return }
    let parentFD: Int32
    do {
      parentFD = try HarnessAdapterPathValidator.openRelativeDirectory(
        rootFD: rootDirFD, components: components.dropLast(), recoverPermission: true)
    } catch HarnessAdapterPathValidator.PathResolutionError.entryNotFound {
      return
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw HarnessAdapterError.ioFailure(error.reason)
    }
    defer { Darwin.close(parentFD) }

    if unlinkat(parentFD, leaf, AT_REMOVEDIR) != 0, errno != ENOENT {
      let safe = HarnessTextSanitizer.sanitizeTitle(leaf)
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(safe) の削除に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }
}
