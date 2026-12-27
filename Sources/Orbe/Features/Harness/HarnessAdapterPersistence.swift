import Darwin
import Foundation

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

  nonisolated(unsafe) static var folderOverride: URL?

  static var folder: URL? {
    if let override = folderOverride { return override }
    return StateDir.base()?
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("adapters", isDirectory: true)
  }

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

  static func activateStaging(
    _ job: StagingJob,
    for kind: HarnessAgentKind,
    in root: RootLocation,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool
  ) async throws {
    try Task.checkCancellation()
    var rollbackTrashes: [String] = []
    let phase1: ActivationPhase1
    do {
      phase1 = try withWriteLock(for: kind) {
        try activateStagingPhase1(
          job, for: kind, in: root, rollbackTrashes: &rollbackTrashes)
      }
    } catch {
      removeTrashesBestEffort(
        rollbackTrashes, in: root,
        context: "remove rolled back staging artifacts for \(kind.rawValue)")
      throw error
    }

    removeTrashesBestEffort(
      phase1.trashes + [job.jobName], in: root,
      context: "remove staging artifacts for \(kind.rawValue)")

    let inUse = await MainActor.run { isKindInUse(kind) }
    guard !inUse else { return }

    let oldTrashes = withWriteLock(for: kind) {
      evictOtherGenerationsPhase2(for: kind, in: root, keeping: phase1.newGeneration)
    }
    removeTrashesBestEffort(
      oldTrashes, in: root, context: "remove old generation for \(kind.rawValue)")
  }
}

private extension HarnessAdapterPersistence {
  struct ActivationPhase1 {
    let newGeneration: String
    let trashes: [String]
  }

  static func activateStagingPhase1(
    _ job: StagingJob,
    for kind: HarnessAgentKind,
    in root: RootLocation,
    rollbackTrashes: inout [String]
  ) throws -> ActivationPhase1 {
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

    let placed: (evictedTrash: String?, pointerID: HarnessPOSIXFileID)
    do {
      placed = try replaceCurrentPointerAtomic(
        in: kindFD, stagingFD: stagingFD, kind: kind, generation: newGeneration)
    } catch {
      if let trash = evictToStagingBestEffort(
        parentFD: versionsFD, name: newGeneration, stagingFD: stagingFD, kind: kind,
        label: "rolled back generation")
      {
        rollbackTrashes.append(trash)
      }
      throw error
    }
    if let evicted = placed.evictedTrash {
      rollbackTrashes.append(evicted)
    }
    try normalizePlacedCurrentPointerCase(in: kindFD, expectedID: placed.pointerID)

    var trashes = placed.evictedTrash.map { [$0] } ?? []
    trashes.append(
      contentsOf: evictUnexpectedKindEntriesToStaging(
        kindFD: kindFD,
        versionsFD: versionsFD,
        stagingFD: stagingFD,
        kind: kind,
        currentPointerID: placed.pointerID
      ))
    return ActivationPhase1(newGeneration: newGeneration, trashes: trashes)
  }

  static func evictOtherGenerationsPhase2(
    for kind: HarnessAgentKind,
    in root: RootLocation,
    keeping activeGeneration: String
  ) -> [String] {
    guard let rootFD = (try? openAdaptersRoot(root, createIfMissing: false)) ?? nil else {
      return []
    }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return [] }
    defer { Darwin.close(stagingFD) }
    guard let kindFD = (try? openOptionalKindDir(rootFD: rootFD, kind: kind)) ?? nil else {
      return []
    }
    defer { Darwin.close(kindFD) }
    guard case .present(let pointer) = readCurrentPointer(in: kindFD, kind: kind),
      pointer.generation.utf8.elementsEqual(activeGeneration.utf8)
    else { return [] }
    guard let versionsFD = (try? openOptionalVersionsDir(kindFD: kindFD, kind: kind)) ?? nil else {
      return []
    }
    defer { Darwin.close(versionsFD) }
    return evictOtherGenerationsToStaging(
      versionsFD: versionsFD, stagingFD: stagingFD, kind: kind, keeping: activeGeneration)
  }
}
