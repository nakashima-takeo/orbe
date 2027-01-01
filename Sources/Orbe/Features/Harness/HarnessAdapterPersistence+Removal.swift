import Darwin
import Foundation
import os

extension HarnessAdapterPersistence {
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

  private static func cleanupOrphanStaging(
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
        Log.harness.warning(
          """
          failed to remove orphan staging for \(kind.rawValue, privacy: .public) \
          (\(name, privacy: .private)): \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    }
  }

  static func removeTreeRelative(
    parentFD: Int32,
    name: String,
    checkCancellation: Bool = false
  ) throws {
    try mappingFailure {
      try HarnessManagedDirectory.removeTree(
        parentFD: parentFD, name: name, checkCancellation: checkCancellation)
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
        let code = errno
        Log.harness.warning(
          """
          failed to remove leftover file for \(kind.rawValue, privacy: .public): \
          \(Log.posixSummary(code), privacy: .public)
          """)
      }
    }
    return trashes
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
      let code = errno
      Log.harness.warning(
        """
        failed to evict \(label, privacy: .public) for \(kind.rawValue, privacy: .public): \
        \(Log.posixSummary(code), privacy: .public)
        """)
      return nil
    }
    return trashName
  }

  static func removeTrashesBestEffort(
    _ trashes: [String],
    in root: RootLocation,
    context: String,
    checkCancellation: Bool = false
  ) {
    guard !trashes.isEmpty else { return }
    if checkCancellation, Task.isCancelled { return }
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    removeTrashesBestEffort(
      trashes, inStagingFD: stagingFD, context: context, checkCancellation: checkCancellation)
  }

  private static func removeTrashesBestEffort(
    _ trashes: [String],
    inStagingFD stagingFD: Int32,
    context: String,
    checkCancellation: Bool = false
  ) {
    for trash in trashes {
      if checkCancellation, Task.isCancelled { return }
      do {
        try removeTreeRelative(
          parentFD: stagingFD, name: trash, checkCancellation: checkCancellation)
      } catch HarnessAdapterError.cancelled {
        return
      } catch {
        Log.harness.warning(
          """
          failed to \(context, privacy: .public): \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    }
  }

  static func unlinkTempFilesBestEffort(
    _ files: [String],
    in kindFD: Int32,
    kind: HarnessAgentKind
  ) {
    for file in files where unlinkat(kindFD, file, 0) != 0 && errno != ENOENT {
      let code = errno
      Log.harness.warning(
        """
        failed to unlink temp pointer for \(kind.rawValue, privacy: .public): \
        \(Log.posixSummary(code), privacy: .public)
        """)
    }
  }

  static func unlinkDSStoreBestEffort(in kindFD: Int32, kind: HarnessAgentKind) {
    if unlinkat(kindFD, dsStoreFileName, 0) != 0, errno != ENOENT {
      let code = errno
      Log.harness.warning(
        """
        failed to unlink .DS_Store for \(kind.rawValue, privacy: .public): \
        \(Log.posixSummary(code), privacy: .public)
        """)
    }
  }

  private static func removeTreeBestEffort(parentFD: Int32, name: String, context: String) {
    do {
      try removeTreeRelative(parentFD: parentFD, name: name, checkCancellation: false)
    } catch {
      Log.harness.warning(
        """
        failed to \(context, privacy: .public): \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }
}
