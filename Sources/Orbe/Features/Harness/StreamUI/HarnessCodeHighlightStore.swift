import Foundation
import OrbeEditorCore

/// コードブロック構文ハイライトのキャッシュキー（NFC / NFD 等を混同しない UTF-8 生等価）。
struct HarnessCodeHighlightKey: Hashable, Sendable {
  let language: String
  let code: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.language.utf8.elementsEqual(rhs.language.utf8)
      && lhs.code.utf8.elementsEqual(rhs.code.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(language.utf8.count)
    for byte in language.utf8 { hasher.combine(byte) }
    hasher.combine(code.utf8.count)
    for byte in code.utf8 { hasher.combine(byte) }
  }
}

/// ハーネスコードブロック専用の非観測ハイライトキャッシュ・インフライト重複排除・キャンセル管理。
/// 非 `@Observable` とすることで、1 ブロックの解析完了が他ブロックの一斉再評価を引き起こさない。
@MainActor
final class HarnessCodeHighlightStore {
  nonisolated static let defaultCacheLimit = 256

  private struct StreamingSnapshot {
    let language: String
    let code: String
    let spans: [HighlightSpan]
  }

  @MainActor
  private final class InFlight {
    var task: Task<Void, Never>?
    var waiters: [UUID: CheckedContinuation<[HighlightSpan], Never>] = [:]
    var isCancelled = false

    func cancel() {
      isCancelled = true
      task?.cancel()
      task = nil
      finish(with: [])
    }

    func finish(with spans: [HighlightSpan]) {
      task = nil
      let pending = waiters.values
      waiters.removeAll()
      for continuation in pending {
        continuation.resume(returning: spans)
      }
    }
  }

  private let registryProvider: @MainActor () -> LanguageRegistry
  private var committedCache: HarnessBoundedCache<HarnessCodeHighlightKey, [HighlightSpan]>
  private var inFlightCommitted: [HarnessCodeHighlightKey: InFlight] = [:]
  private var activeStreamingTasks: [UUID: Task<[HighlightSpan], Never>] = [:]
  private var latestStreaming: StreamingSnapshot?

  init(
    limit: Int = defaultCacheLimit,
    registryProvider: @escaping @MainActor () -> LanguageRegistry = AppSyntaxRegistry.current
  ) {
    self.committedCache = HarnessBoundedCache(limit: limit)
    self.registryProvider = registryProvider
  }

  /// 確定キャッシュに結果があれば即座に返す。
  func cachedSpans(language: String, code: String) -> [HighlightSpan]? {
    let key = HarnessCodeHighlightKey(language: language, code: code)
    return committedCache.existingValue(for: key)
  }

  /// 直近のストリーミング解析結果が UTF-8 生一致または生プレフィックス一致すれば返す（確定キャッシュとは独立）。
  func streamingFallbackSpans(language: String, code: String) -> [HighlightSpan]? {
    guard let snapshot = latestStreaming,
      !snapshot.code.isEmpty,
      snapshot.language.utf8.elementsEqual(language.utf8),
      code.utf8.starts(with: snapshot.code.utf8)
    else { return nil }
    return snapshot.spans
  }

  /// 静止プレビュー・テスト用の同期解決。確定キャッシュへも格納する。
  func highlightSync(language: String, code: String) -> [HighlightSpan] {
    let key = HarnessCodeHighlightKey(language: language, code: code)
    let registry = registryProvider()
    return committedCache.value(for: key) {
      registry.highlightSync(code: code, language: language)
    }
  }

  /// 確定済みコードブロックを非同期解析して確定キャッシュへ格納する（同一キーはインフライト合流）。
  func highlightCommitted(language: String, code: String) async -> [HighlightSpan] {
    guard !Task.isCancelled else { return [] }
    let key = HarnessCodeHighlightKey(language: language, code: code)
    if let cached = committedCache.existingValue(for: key) { return cached }
    let waiterId = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: [])
          return
        }
        if let cached = committedCache.existingValue(for: key) {
          continuation.resume(returning: cached)
          return
        }
        if let existing = inFlightCommitted[key] {
          existing.waiters[waiterId] = continuation
          return
        }
        let entry = InFlight()
        entry.waiters[waiterId] = continuation
        inFlightCommitted[key] = entry
        startCommittedTask(for: entry, key: key)
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.cancelCommittedWaiter(id: waiterId, for: key)
      }
    }
  }

  private func startCommittedTask(for entry: InFlight, key: HarnessCodeHighlightKey) {
    let registry = registryProvider()
    entry.task = Task { @MainActor [weak self, entry] in
      guard !entry.isCancelled, !Task.isCancelled else {
        entry.finish(with: [])
        return
      }
      let spans = await registry.highlight(code: key.code, language: key.language)
      guard let self else {
        entry.finish(with: [])
        return
      }
      self.completeCommitted(entry: entry, key: key, spans: spans)
    }
  }

  private func completeCommitted(
    entry: InFlight,
    key: HarnessCodeHighlightKey,
    spans: [HighlightSpan]
  ) {
    guard !entry.isCancelled, !Task.isCancelled, inFlightCommitted[key] === entry else {
      entry.finish(with: [])
      return
    }
    inFlightCommitted.removeValue(forKey: key)
    _ = committedCache.value(for: key) { spans }
    entry.finish(with: spans)
  }

  private func cancelCommittedWaiter(id waiterId: UUID, for key: HarnessCodeHighlightKey) {
    guard let entry = inFlightCommitted[key],
      let continuation = entry.waiters.removeValue(forKey: waiterId)
    else { return }
    continuation.resume(returning: [])
    if entry.waiters.isEmpty {
      inFlightCommitted.removeValue(forKey: key)
      entry.cancel()
    }
  }

  /// ストリーミング中の末尾コードブロックを非同期解析する（確定キャッシュへは書き込まず、単一スロットだけ更新する）。
  func highlightStreaming(language: String, code: String) async -> [HighlightSpan] {
    guard !Task.isCancelled else { return [] }
    let id = UUID()
    let registry = registryProvider()
    let task = Task {
      await registry.highlight(code: code, language: language)
    }
    activeStreamingTasks[id] = task
    return await withTaskCancellationHandler {
      let spans = await task.value
      let wasActive = activeStreamingTasks.removeValue(forKey: id) != nil
      guard wasActive, !Task.isCancelled, !task.isCancelled else { return [] }
      latestStreaming = StreamingSnapshot(language: language, code: code, spans: spans)
      return spans
    } onCancel: {
      task.cancel()
      Task { @MainActor [weak self] in
        self?.activeStreamingTasks.removeValue(forKey: id)
      }
    }
  }

  /// タブ閉鎖・モデル破棄時に進行中の全解析タスクをキャンセルして Tree-sitter C 層まで即時停止する。
  func cancelAll() {
    let entries = Array(inFlightCommitted.values)
    inFlightCommitted.removeAll()
    for entry in entries {
      entry.cancel()
    }
    for task in activeStreamingTasks.values {
      task.cancel()
    }
    activeStreamingTasks.removeAll()
    latestStreaming = nil
  }
}
