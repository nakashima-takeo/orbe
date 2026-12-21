import Foundation

/// 設定パレット 1 開封ごとの拡張カタログ要約。開封時の初回集計をメインスレッド外で 1 回だけ走らせ、
/// 設定 DB の外部変更（信頼・プラグイン有効化・破損）を root と開いているサブパレットへ配る。
/// サブパレット自身の書込は `performMutation` で囲み、同期通知による二重走査を起こさない。
@MainActor
final class HarnessExtensionSummarySession {
  typealias Loader = @Sendable (HarnessExtensionScanRequest) -> HarnessExtensionCatalog

  private let context: HarnessSettingsContext
  private let loader: Loader
  private(set) var summary: HarnessExtensionSummary?
  /// 要約が変わったとき（root の再描画契機）。
  var onChange: () -> Void = {}

  private var hasStarted = false
  private var activeTask: Task<Void, Never>?
  private var generation = 0
  private var storeObserver: UUID?
  private var lastObservedExtensions: HarnessExtensionConfigState?
  private var isPerformingSelfMutation = false
  private var listeners: [UUID: (HarnessConfigChangeKind) -> Void] = [:]

  init(context: HarnessSettingsContext, loader: @escaping Loader = { $0.load() }) {
    self.context = context
    self.loader = loader
  }

  deinit {
    activeTask?.cancel()
  }

  /// 走査中か（テストと撮影が完了を待つために読む）。
  var isScanning: Bool { activeTask != nil }

  /// root「リポジトリの信頼」行の補足（初回集計の完了前は出さない）。
  func repositoryTrustDetail(l10n: LocalizationStore) -> String? {
    guard context.configStore.isAvailable else {
      return l10n.string(.settingsHarnessExtDbUnavailable)
    }
    return summary?.repositoryTrustDetail(l10n: l10n)
  }

  /// root「プラグイン」行の補足（初回集計の完了前は出さない）。
  func pluginsDetail(l10n: LocalizationStore) -> String? {
    guard context.configStore.isAvailable else {
      return l10n.string(.settingsHarnessExtDbUnavailable)
    }
    return summary?.pluginsDetail(l10n: l10n)
  }

  /// root「ローカル単発」行の補足（初回集計の完了前は出さない）。
  func standaloneDetail(l10n: LocalizationStore) -> String? {
    guard context.configStore.isAvailable else {
      return l10n.string(.settingsHarnessExtDbUnavailable)
    }
    return summary?.standaloneDetail(l10n: l10n)
  }

  /// 開封時の初回集計。2 回目以降の呼び出しは何もしない。
  func startInitialLoadIfNeeded() {
    guard !hasStarted else { return }
    hasStarted = true
    ensureObserving()
    scheduleScan()
  }

  /// サブパレット入場・書込直後の同期読込。要約も同時に確定する。
  func loadNow() -> (config: HarnessConfigSnapshot, catalog: HarnessExtensionCatalog) {
    let config = context.configStore.snapshot()
    let catalog = context.extensionScanRequest(config: config).load()
    update(from: catalog, config: config)
    return (config, catalog)
  }

  /// 同期で読み込んだカタログで要約を確定し、進行中の走査を無効にする。
  func update(from catalog: HarnessExtensionCatalog, config: HarnessConfigSnapshot) {
    invalidateScan()
    lastObservedExtensions = config.extensions
    apply(HarnessExtensionSummary(catalog: catalog))
  }

  /// サブパレット自身の書込。書込中に同期で届く変更通知は外部変更として扱わない。
  func performMutation(_ write: () throws -> Void) rethrows {
    isPerformingSelfMutation = true
    defer { isPerformingSelfMutation = false }
    try write()
  }

  /// 外部変更の購読（サブパレットが `willLeave()` で解除する）。
  func addListener(_ handler: @escaping (HarnessConfigChangeKind) -> Void) -> UUID {
    ensureObserving()
    let id = UUID()
    listeners[id] = handler
    return id
  }

  func removeListener(_ id: UUID) {
    listeners.removeValue(forKey: id)
  }

  /// パレットの閉鎖・別オーバーレイへの切替・終了時の後始末（冪等）。
  func cancel() {
    invalidateScan()
    listeners = [:]
    if let storeObserver {
      context.configStore.removeChangeObserver(storeObserver)
      self.storeObserver = nil
    }
  }

  private func ensureObserving() {
    guard storeObserver == nil else { return }
    lastObservedExtensions = lastObservedExtensions ?? context.configStore.snapshot().extensions
    storeObserver = context.configStore.addChangeObserver { [weak self] kind in
      self?.handleStoreChange(kind)
    }
  }

  private func handleStoreChange(_ kind: HarnessConfigChangeKind) {
    guard !isPerformingSelfMutation else { return }
    switch kind {
    case .databaseFault:
      invalidateScan()
      lastObservedExtensions = context.configStore.snapshot().extensions
      notifyListeners(kind)
      onChange()
    case .trust, .pluginEnablement:
      let current = context.configStore.snapshot().extensions
      guard current != lastObservedExtensions else { return }
      notifyListeners(kind)
      if hasStarted, context.configStore.snapshot().extensions != lastObservedExtensions {
        scheduleScan()
      }
    case .fallbackPriorities:
      notifyListeners(kind)
    case .reservedPools, .manualSelection:
      break
    }
  }

  private func notifyListeners(_ kind: HarnessConfigChangeKind) {
    for handler in Array(listeners.values) {
      handler(kind)
    }
  }

  private func scheduleScan() {
    invalidateScan()
    let config = context.configStore.snapshot()
    lastObservedExtensions = config.extensions
    let request = context.extensionScanRequest(config: config)
    let loader = loader
    let expected = generation
    activeTask = Task { [weak self] in
      let catalog = await Task.detached(priority: .userInitiated) { loader(request) }.value
      guard !Task.isCancelled, let self, self.generation == expected else { return }
      self.activeTask = nil
      self.apply(HarnessExtensionSummary(catalog: catalog))
    }
  }

  private func invalidateScan() {
    generation += 1
    activeTask?.cancel()
    activeTask = nil
  }

  private func apply(_ next: HarnessExtensionSummary) {
    summary = next
    onChange()
  }
}
