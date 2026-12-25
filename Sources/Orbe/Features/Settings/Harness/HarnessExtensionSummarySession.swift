import Foundation

@MainActor
final class HarnessExtensionSummarySession {
  private let context: HarnessSettingsContext
  private(set) var summary: HarnessExtensionSummary?
  var onChange: () -> Void = {}

  private var hasStarted = false
  private var activeTask: Task<Void, Never>?
  private var generation = 0
  private var storeObserver: UUID?
  private var lastObservedExtensions: HarnessExtensionConfigState?
  private var isPerformingSelfMutation = false
  private var listeners: [UUID: (HarnessConfigChangeKind) -> Void] = [:]

  init(context: HarnessSettingsContext) {
    self.context = context
  }

  deinit {
    activeTask?.cancel()
  }

  var isScanning: Bool { activeTask != nil }

  func repositoryTrustDetail(l10n: LocalizationStore) -> String? {
    guard context.configStore.isAvailable else {
      return l10n.string(.settingsHarnessExtDbUnavailable)
    }
    return summary?.repositoryTrustDetail(l10n: l10n)
  }

  func pluginsDetail(l10n: LocalizationStore) -> String? {
    guard context.configStore.isAvailable else {
      return l10n.string(.settingsHarnessExtDbUnavailable)
    }
    return summary?.pluginsDetail(l10n: l10n)
  }

  func standaloneDetail(l10n: LocalizationStore) -> String? {
    guard context.configStore.isAvailable else {
      return l10n.string(.settingsHarnessExtDbUnavailable)
    }
    return summary?.standaloneDetail(l10n: l10n)
  }

  func startInitialLoadIfNeeded() {
    guard !hasStarted else { return }
    hasStarted = true
    ensureObserving()
    scheduleScan()
  }

  func loadNow() -> (config: HarnessConfigSnapshot, catalog: HarnessExtensionCatalog) {
    let config = context.configStore.snapshot()
    let catalog = context.extensionScanRequest(config: config).load()
    update(from: catalog, config: config)
    return (config, catalog)
  }

  private func update(from catalog: HarnessExtensionCatalog, config: HarnessConfigSnapshot) {
    invalidateScan()
    lastObservedExtensions = config.extensions
    apply(HarnessExtensionSummary(catalog: catalog))
  }

  func performMutation(_ write: () throws -> Void) rethrows {
    isPerformingSelfMutation = true
    defer { isPerformingSelfMutation = false }
    try write()
  }

  func addListener(_ handler: @escaping (HarnessConfigChangeKind) -> Void) -> UUID {
    ensureObserving()
    let id = UUID()
    listeners[id] = handler
    return id
  }

  func removeListener(_ id: UUID) {
    listeners.removeValue(forKey: id)
  }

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
      onChange()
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
    let expected = generation
    activeTask = Task { [weak self] in
      let catalog = await Task.detached(priority: .userInitiated) { request.load() }.value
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
