import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private struct RemovalFrame {
    let components: [String]
    let entered: Bool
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
    excluding: Set<String> = [],
    checkCancellation: Bool = false
  ) {
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    cleanupOrphanStaging(
      for: kind, inStagingFD: stagingFD, excluding: excluding,
      checkCancellation: checkCancellation)
  }

  static func cleanupOrphanStaging(
    for kind: HarnessAgentKind,
    inRootFD rootFD: Int32,
    checkCancellation: Bool = false
  ) {
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    cleanupOrphanStaging(
      for: kind, inStagingFD: stagingFD, checkCancellation: checkCancellation)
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

  static func evictUnexpectedKindEntriesToStaging(
    kindFD: Int32,
    versionsFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    currentPointerID: HarnessPOSIXFileID? = nil
  ) -> [String] {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: kindFD) else {
      return []
    }
    var versionsStat = stat()
    let versionsID =
      fstat(versionsFD, &versionsStat) == 0 ? HarnessPOSIXFileID(versionsStat) : nil
    var trashes: [String] = []
    for name in names
    where !name.utf8.elementsEqual(currentPointerFileName.utf8)
      && !name.utf8.elementsEqual(versionsDirectoryName.utf8)
    {
      var st = stat()
      guard fstatat(kindFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
      let entryID = HarnessPOSIXFileID(st)
      if let versionsID, entryID == versionsID { continue }
      if let currentPointerID, entryID == currentPointerID { continue }
      if (st.st_mode & S_IFMT) == S_IFDIR {
        if let trash = evictToStagingBestEffort(
          parentFD: kindFD, name: name, stagingFD: stagingFD, kind: kind, label: "leftover dir")
        {
          trashes.append(trash)
        }
      } else if unlinkat(kindFD, name, 0) != 0, errno != ENOENT {
        let msg = String(cString: strerror(errno))
        NSLog("%@", "[harness] failed to remove leftover file for \(kind.rawValue): \(msg)")
      }
    }
    return trashes
  }

  static func cleanupUnexpectedKindEntriesBestEffort(
    kindFD: Int32,
    versionsFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    currentPointerID: HarnessPOSIXFileID? = nil
  ) {
    let trashes = evictUnexpectedKindEntriesToStaging(
      kindFD: kindFD,
      versionsFD: versionsFD,
      stagingFD: stagingFD,
      kind: kind,
      currentPointerID: currentPointerID
    )
    removeTrashesBestEffort(
      trashes, inStagingFD: stagingFD, context: "remove leftover dir for \(kind.rawValue)")
  }

  static func evictOtherGenerationsToStaging(
    versionsFD: Int32,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    keeping activeGeneration: String
  ) -> [String] {
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: versionsFD) else {
      return []
    }
    var trashes: [String] = []
    for name in names where !name.utf8.elementsEqual(activeGeneration.utf8) {
      if let trash = evictToStagingBestEffort(
        parentFD: versionsFD, name: name, stagingFD: stagingFD, kind: kind, label: "old generation")
      {
        trashes.append(trash)
      }
    }
    return trashes
  }

  static func evictToStagingBestEffort(
    parentFD: Int32,
    name: String,
    stagingFD: Int32,
    kind: HarnessAgentKind,
    label: String
  ) -> String? {
    let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
    guard renameat(parentFD, name, stagingFD, trashName) == 0 else {
      let msg = String(cString: strerror(errno))
      NSLog("%@", "[harness] failed to evict \(label) for \(kind.rawValue): \(msg)")
      return nil
    }
    return trashName
  }

  static func removeTrashesBestEffort(
    _ trashes: [String],
    in root: RootLocation,
    context: String
  ) {
    guard !trashes.isEmpty else { return }
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    removeTrashesBestEffort(trashes, inStagingFD: stagingFD, context: context)
  }

  static func removeTrashesBestEffort(
    _ trashes: [String],
    inStagingFD stagingFD: Int32,
    context: String
  ) {
    for trash in trashes {
      removeTreeBestEffort(parentFD: stagingFD, name: trash, context: context)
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

  static func unlinkDSStoreBestEffort(in kindFD: Int32, kind: HarnessAgentKind) {
    if unlinkat(kindFD, dsStoreFileName, 0) != 0, errno != ENOENT {
      let msg = String(cString: strerror(errno))
      NSLog("%@", "[harness] failed to unlink .DS_Store for \(kind.rawValue): \(msg)")
    }
  }

  static func removeTreeBestEffort(parentFD: Int32, name: String, context: String) {
    do {
      try removeTreeRelative(parentFD: parentFD, name: name, checkCancellation: false)
    } catch {
      NSLog("%@", "[harness] failed to \(context): \(error)")
    }
  }

  private static func openDirRecoveringPermission(parentFD: Int32, name: String) throws -> Int32? {
    var fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0, errno == EACCES {
      _ = fchmodat(parentFD, name, 0o700, AT_SYMLINK_NOFOLLOW)
      fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard fd >= 0 else {
      let code = errno
      if code == ENOENT { return nil }
      let safe = HarnessTextSanitizer.sanitizeTitle(name)
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(safe) を開けません（\(String(cString: strerror(code)))）")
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
      let code = errno
      let safe = HarnessTextSanitizer.sanitizeTitle(leaf)
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(safe) の削除に失敗しました（\(String(cString: strerror(code)))）")
    }
  }
}
