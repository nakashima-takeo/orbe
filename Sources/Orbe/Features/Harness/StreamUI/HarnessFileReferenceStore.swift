import Foundation

/// 実在確認の基準。`revision` は確認し直す契機ごとに進む。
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

/// 実在確認の結果。`path` は候補のうち最初に実在した絶対パス（どれも無ければ `nil`）。
struct HarnessFileReferenceResolution: Equatable, Sendable {
  let path: String?
}

/// 文字列が指すパスを実在する絶対パスへ解決する、非観測の有界キャッシュ。確認はメインスレッドの外で行い、同じキーの
/// 確認中は合流する。
@MainActor
final class HarnessFileReferenceStore {
  nonisolated static let cacheLimit = 256

  private let fileExists: @Sendable (String) -> Bool
  private var cache = HarnessBoundedCache<HarnessFileReferenceKey, HarnessFileReferenceResolution>(
    limit: cacheLimit)
  private var inFlight: [HarnessFileReferenceKey: Task<HarnessFileReferenceResolution, Never>] = [:]
  /// 手放した確認の結果を書き込まないための世代。
  private var generation: UInt64 = 0

  nonisolated init(
    fileExists: @escaping @Sendable (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    }
  ) {
    self.fileExists = fileExists
  }

  /// 確認済みの結果。
  func cached(_ key: HarnessFileReferenceKey) -> HarnessFileReferenceResolution? {
    cache.existingValue(for: key)
  }

  /// 静止描画用の同期の確認。
  func resolveSync(_ key: HarnessFileReferenceKey) -> HarnessFileReferenceResolution {
    cache.value(for: key) { Self.firstExisting(key, fileExists: fileExists) }
  }

  func resolve(_ key: HarnessFileReferenceKey) async -> HarnessFileReferenceResolution {
    if let cached = cached(key) { return cached }
    let started = generation
    let task = inFlight[key] ?? startCheck(key)
    let resolution = await task.value
    if generation == started {
      inFlight[key] = nil
      _ = cache.value(for: key) { resolution }
    }
    return resolution
  }

  /// 確認済みの結果を捨て、進行中の確認を手放す。待っている呼び出し元は、手放した確認の結果をそのまま受け取る。
  func invalidate() {
    generation &+= 1
    cache = HarnessBoundedCache(limit: Self.cacheLimit)
    inFlight.removeAll()
  }

  func cancelAll() {
    for task in inFlight.values { task.cancel() }
    invalidate()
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
    HarnessFileReferenceResolution(
      path: HarnessLocalPathReference.candidates(
        path: key.path, cwd: key.cwd, worktreeRoot: key.worktreeRoot
      ).first(where: fileExists))
  }
}
