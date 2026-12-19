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
  nonisolated static let streamingThrottleNanoseconds: UInt64 = 150_000_000

  private final class InFlight {
    let task: Task<[HighlightSpan], Never>
    var waiters = 0

    init(task: Task<[HighlightSpan], Never>) {
      self.task = task
    }
  }

  private let registryProvider: @MainActor () -> LanguageRegistry
  private var committedCache: HarnessBoundedCache<HarnessCodeHighlightKey, [HighlightSpan]>
  private var inFlightCommitted: [HarnessCodeHighlightKey: InFlight] = [:]
  private var activeStreamingTasks: [UUID: Task<[HighlightSpan], Never>] = [:]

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
    let key = HarnessCodeHighlightKey(language: language, code: code)
    if let cached = committedCache.existingValue(for: key) { return cached }
    let entry: InFlight
    if let existing = inFlightCommitted[key] {
      entry = existing
    } else {
      let registry = registryProvider()
      let task = Task {
        await registry.highlight(code: code, language: language)
      }
      entry = InFlight(task: task)
      inFlightCommitted[key] = entry
    }
    entry.waiters += 1
    return await withTaskCancellationHandler {
      let spans = await entry.task.value
      let cancelled = entry.task.isCancelled
      entry.waiters = max(0, entry.waiters - 1)
      if inFlightCommitted[key] === entry, entry.waiters == 0 {
        inFlightCommitted.removeValue(forKey: key)
      }
      if !cancelled {
        _ = committedCache.value(for: key) { spans }
      }
      return spans
    } onCancel: {
      Task { @MainActor [weak self, weak entry] in
        guard let self, let entry else { return }
        entry.waiters = max(0, entry.waiters - 1)
        if entry.waiters == 0, self.inFlightCommitted[key] === entry {
          self.inFlightCommitted.removeValue(forKey: key)
          entry.task.cancel()
        }
      }
    }
  }

  /// ストリーミング中の末尾コードブロックを非同期解析する（確定キャッシュへは書き込まない）。
  func highlightStreaming(language: String, code: String) async -> [HighlightSpan] {
    let id = UUID()
    let registry = registryProvider()
    let task = Task {
      await registry.highlight(code: code, language: language)
    }
    activeStreamingTasks[id] = task
    return await withTaskCancellationHandler {
      let spans = await task.value
      activeStreamingTasks.removeValue(forKey: id)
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
    for entry in inFlightCommitted.values {
      entry.task.cancel()
    }
    inFlightCommitted.removeAll()
    for task in activeStreamingTasks.values {
      task.cancel()
    }
    activeStreamingTasks.removeAll()
  }
}
