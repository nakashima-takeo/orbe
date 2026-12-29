import Foundation

struct HarnessFileReferenceScope: Equatable, Sendable {
  var cwd = ""
  var worktreeRoot = ""
  var revision: UInt64 = 0
}

struct HarnessFileReferenceKey: Hashable, Sendable {
  let cwd: String
  let worktreeRoot: String
  let path: String

  init(path: String, scope: HarnessFileReferenceScope) {
    cwd = scope.cwd
    worktreeRoot = scope.worktreeRoot
    self.path = path
  }
}

struct HarnessFileReferenceResolution: Equatable, Sendable {
  let path: String?
}

@MainActor
final class HarnessFileReferenceStore {
  private struct Checked {
    let resolution: HarnessFileReferenceResolution
    let generation: UInt64
  }

  nonisolated static let cacheLimit = 1_024

  private let fileExists: @Sendable (String) -> Bool
  private var cache = HarnessBoundedCache<HarnessFileReferenceKey, Checked>(limit: cacheLimit)
  private var inFlight: [HarnessFileReferenceKey: Task<HarnessFileReferenceResolution, Never>] = [:]
  private var generation: UInt64 = 0

  nonisolated init(
    fileExists: @escaping @Sendable (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    }
  ) {
    self.fileExists = fileExists
  }

  func latest(_ key: HarnessFileReferenceKey) -> HarnessFileReferenceResolution? {
    cache.existingValue(for: key)?.resolution
  }

  func resolveSync(_ key: HarnessFileReferenceKey) -> HarnessFileReferenceResolution {
    if let current = current(key) { return current }
    let resolution = Self.firstExisting(key, fileExists: fileExists)
    store(resolution, for: key)
    return resolution
  }

  func resolve(_ key: HarnessFileReferenceKey) async -> HarnessFileReferenceResolution {
    if let current = current(key) { return current }
    let started = generation
    let task = inFlight[key] ?? startCheck(key)
    let resolution = await task.value
    if generation == started {
      inFlight[key] = nil
      store(resolution, for: key)
    }
    return resolution
  }

  func invalidate() {
    generation &+= 1
    inFlight.removeAll()
  }

  func cancelAll() {
    for task in inFlight.values { task.cancel() }
    invalidate()
  }

  private func current(_ key: HarnessFileReferenceKey) -> HarnessFileReferenceResolution? {
    guard let checked = cache.existingValue(for: key), checked.generation == generation else {
      return nil
    }
    return checked.resolution
  }

  private func store(
    _ resolution: HarnessFileReferenceResolution, for key: HarnessFileReferenceKey
  ) {
    cache.setValue(Checked(resolution: resolution, generation: generation), for: key)
  }

  private func startCheck(
    _ key: HarnessFileReferenceKey
  ) -> Task<HarnessFileReferenceResolution, Never> {
    let task = Task.detached(priority: .userInitiated) { [fileExists] in
      Self.firstExisting(key, fileExists: { !Task.isCancelled && fileExists($0) })
    }
    inFlight[key] = task
    return task
  }

  private nonisolated static func firstExisting(
    _ key: HarnessFileReferenceKey, fileExists: (String) -> Bool
  ) -> HarnessFileReferenceResolution {
    let existing = HarnessLocalPathReference.candidates(
      path: key.path, cwd: key.cwd, worktreeRoot: key.worktreeRoot
    ).first(where: fileExists)
    return HarnessFileReferenceResolution(
      path: existing.map {
        URL(filePath: $0, directoryHint: .notDirectory).standardizedFileURL.path
      })
  }
}
