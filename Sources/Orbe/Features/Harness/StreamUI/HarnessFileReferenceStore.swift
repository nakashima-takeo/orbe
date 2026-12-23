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

/// 実在確認の結果。`path` は、候補のうち最初に実在したパスを `..` を畳んだ絶対パスにしたもの（どれも無ければ `nil`）。
struct HarnessFileReferenceResolution: Equatable, Sendable {
  let path: String?
}

/// 文字列が指すパスを実在する絶対パスへ解決する、非観測の有界キャッシュ。確認はメインスレッドの外で行い、同じキーの
/// 確認中は合流する。確かめ直しの間も直前の結果を読めるので、作り直されたビューの表示が途切れない。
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
  /// 確かめ直しの世代。前の世代の結果は `resolve` が確かめ直し、手放した確認の結果は書き込まない。
  private var generation: UInt64 = 0

  nonisolated init(
    fileExists: @escaping @Sendable (String) -> Bool = {
      FileManager.default.fileExists(atPath: $0)
    }
  ) {
    self.fileExists = fileExists
  }

  /// 最後に確かめた結果。確かめ直しの間は、直前の結果を返す。
  func latest(_ key: HarnessFileReferenceKey) -> HarnessFileReferenceResolution? {
    cache.existingValue(for: key)?.resolution
  }

  /// 静止描画用の同期の確認。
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

  /// 次の `resolve` から確かめ直し、進行中の確認を手放す。待っている呼び出し元は、手放した確認の結果をそのまま受け取る。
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

  /// `..` を先に畳むと、`missing/../a.txt` のように書かれたままでは実在しないパスも実在するとみなすので、確かめた後に畳む。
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
