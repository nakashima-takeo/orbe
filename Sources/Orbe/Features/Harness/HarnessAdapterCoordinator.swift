import Foundation
import Observation

@MainActor
@Observable
final class HarnessAdapterCoordinator {
  enum Notice: Equatable {
    case installed(HarnessSemVer, autoRetried: Bool)
    case updated(HarnessSemVer, autoRetried: Bool)
    case uninstalled(autoRetried: Bool)
    case cancelled
  }

  struct AvailabilityChange: Equatable {
    let kinds: Set<HarnessAgentKind>
    let replacedInstallation: Bool
  }

  private struct RecordedError {
    let error: HarnessAdapterError
    let expiresOnAvailability: Bool
  }

  private struct Operation {
    let isInstall: Bool
    let task: Task<Void, Never>
    var autoRetriedOnStart = false
  }

  let manager: HarnessAdapterManager

  private(set) var registrySnapshot: HarnessRegistrySnapshot?
  private(set) var isFetchingRegistry = false
  private(set) var isCancellingRegistryFetch = false
  private(set) var registryError: HarnessAdapterError?
  private(set) var activeOperationKinds: Set<HarnessAgentKind> = []
  private(set) var cancellingKinds: Set<HarnessAgentKind> = []
  private(set) var progressByKind: [HarnessAgentKind: HarnessAdapterProgress] = [:]
  private var recordedErrors: [HarnessAgentKind: RecordedError] = [:]
  private(set) var noticeByKind: [HarnessAgentKind: Notice] = [:]
  private(set) var isTerminating = false

  @ObservationIgnored
  var onAvailabilityChange: (@MainActor (AvailabilityChange) -> Set<HarnessAgentKind>)?
  @ObservationIgnored var onOperationsBecameIdle: (@MainActor () -> Void)?
  @ObservationIgnored var onMilestoneChange: (@MainActor () -> Void)?
  @ObservationIgnored private var fetchTask: Task<Bool, Never>?
  @ObservationIgnored private var operations: [HarnessAgentKind: Operation] = [:]

  var errorByKind: [HarnessAgentKind: HarnessAdapterError] {
    recordedErrors.mapValues(\.error)
  }

  init(manager: HarnessAdapterManager) {
    self.manager = manager
    manager.onStateChange = { [weak self] kind in
      self?.syncProgress(for: kind)
    }
  }

  var canMutateAdapters: Bool { manager.canMutateAdapters }

  var hasActiveOperations: Bool {
    !activeOperationKinds.isEmpty
  }

  var hasPendingWork: Bool {
    fetchTask != nil || !operations.isEmpty
  }

  var installingKinds: Set<HarnessAgentKind> {
    Set(operations.filter(\.value.isInstall).keys)
  }

  func installTask(for kind: HarnessAgentKind) -> Task<Void, Never>? {
    guard let operation = operations[kind], operation.isInstall else { return nil }
    return operation.task
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    manager.isKindInUse(kind)
  }

  func isOperationActive(for kind: HarnessAgentKind) -> Bool {
    activeOperationKinds.contains(kind)
  }

  @discardableResult
  func fetchRegistry() -> Task<Bool, Never>? {
    guard !isTerminating else { return nil }
    if let fetchTask { return fetchTask }
    isFetchingRegistry = true
    isCancellingRegistryFetch = false
    registryError = nil
    let task = Task { @MainActor [weak self] () -> Bool in
      guard let self else { return false }
      var succeeded = false
      do {
        let snapshot = try await self.manager.fetchRegistry()
        if !self.isCancellingRegistryFetch && !Task.isCancelled {
          self.registrySnapshot = snapshot
          self.registryError = nil
          succeeded = true
        }
      } catch {
        let normalized = Self.normalizeError(error)
        if normalized != .cancelled && !self.isCancellingRegistryFetch && !Task.isCancelled {
          self.registryError = normalized
        }
      }
      self.isFetchingRegistry = false
      self.isCancellingRegistryFetch = false
      self.fetchTask = nil
      self.onMilestoneChange?()
      return succeeded
    }
    fetchTask = task
    onMilestoneChange?()
    return task
  }

  func cancelRegistryFetch() {
    guard let task = fetchTask, !isCancellingRegistryFetch else { return }
    isCancellingRegistryFetch = true
    task.cancel()
    onMilestoneChange?()
  }

  func install(kind: HarnessAgentKind, wasUnavailable: Bool = true) {
    guard canStartOperation(for: kind), let entry = registrySnapshot?.entry(for: kind) else {
      return
    }
    recordDeclined(false, for: kind)
    startInstalls([entry], autoExpireErrorOnAvailability: wasUnavailable)
  }

  func installAutomatically(_ entries: [HarnessRegistryEntry]) {
    startInstalls(
      entries.filter { canStartOperation(for: $0.kind) }, autoExpireErrorOnAvailability: true)
  }

  func update(kind: HarnessAgentKind) {
    guard canStartOperation(for: kind), let entry = registrySnapshot?.entry(for: kind) else {
      return
    }
    let manager = self.manager
    runOperation(
      kind: kind, isInstall: false,
      work: { try await manager.update(using: entry) },
      onSuccess: { [weak self] manifest, _ in
        guard let self else { return }
        let retried = self.notifyAvailabilityChange([kind], replacedInstallation: true)
        self.noticeByKind[kind] = .updated(
          manifest.version, autoRetried: retried.contains(kind))
      })
    onMilestoneChange?()
  }

  func uninstall(kind: HarnessAgentKind) {
    guard canStartOperation(for: kind) else { return }
    recordDeclined(true, for: kind)
    let manager = self.manager
    runOperation(
      kind: kind, isInstall: false,
      work: { try await manager.uninstall(kind) },
      onSuccess: { [weak self] removed, _ in
        guard let self, removed else { return }
        let retried = self.notifyAvailabilityChange([kind], replacedInstallation: true)
        self.noticeByKind[kind] = .uninstalled(autoRetried: retried.contains(kind))
      })
    onMilestoneChange?()
  }

  func cancel(kind: HarnessAgentKind) {
    guard isOperationActive(for: kind), !cancellingKinds.contains(kind) else { return }
    if installingKinds.contains(kind) { recordDeclined(true, for: kind) }
    cancellingKinds.insert(kind)
    manager.cancel(kind: kind)
    operations[kind]?.task.cancel()
    onMilestoneChange?()
  }

  func markTerminating() {
    isTerminating = true
  }

  func cancelAll() {
    markTerminating()
    fetchTask?.cancel()
    for operation in operations.values {
      operation.task.cancel()
    }
    manager.cancelAll()
  }

  func cancelAllAndWait() async {
    cancelAll()
    if let pendingFetch = fetchTask {
      _ = await pendingFetch.value
    }
    for operation in Array(operations.values) {
      await operation.task.value
    }
    await manager.cancelAllAndWait()
  }

  private func canStartOperation(for kind: HarnessAgentKind) -> Bool {
    !isTerminating && !isOperationActive(for: kind)
  }

  private func startInstalls(
    _ entries: [HarnessRegistryEntry],
    autoExpireErrorOnAvailability: Bool
  ) {
    guard !entries.isEmpty else { return }
    let manager = self.manager
    for entry in entries {
      let kind = entry.kind
      runOperation(
        kind: kind, isInstall: true,
        autoExpireErrorOnAvailability: autoExpireErrorOnAvailability,
        work: { try await manager.install(entry) },
        onSuccess: { [weak self] manifest, autoRetriedOnStart in
          guard let self else { return }
          let retried = self.notifyAvailabilityChange([kind], replacedInstallation: true)
          self.noticeByKind[kind] = .installed(
            manifest.version, autoRetried: autoRetriedOnStart || retried.contains(kind))
        })
    }
    for kind in notifyAvailabilityChange(Set(entries.map(\.kind)), replacedInstallation: false) {
      operations[kind]?.autoRetriedOnStart = true
    }
    onMilestoneChange?()
  }

  private func notifyAvailabilityChange(
    _ kinds: Set<HarnessAgentKind>, replacedInstallation: Bool
  ) -> Set<HarnessAgentKind> {
    onAvailabilityChange?(.init(kinds: kinds, replacedInstallation: replacedInstallation)) ?? []
  }

  private func recordDeclined(_ isDeclined: Bool, for kind: HarnessAgentKind) {
    AppStatePersistence.update { file in
      var declined = file.declinedHarnessAdapters ?? []
      declined.removeAll { $0 == kind.rawValue }
      if isDeclined { declined.append(kind.rawValue) }
      file.declinedHarnessAdapters = declined.isEmpty ? nil : declined
    }
  }

  private func runOperation<T: Sendable>(
    kind: HarnessAgentKind,
    isInstall: Bool,
    autoExpireErrorOnAvailability: Bool = false,
    work: @escaping @MainActor () async throws -> T,
    onSuccess: @escaping @MainActor (_ result: T, _ autoRetriedOnStart: Bool) -> Void
  ) {
    prepareOperationSlot(for: kind)
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let result = try await work()
        let operation = self.clearOperationSlot(for: kind)
        if !self.isTerminating {
          onSuccess(result, operation?.autoRetriedOnStart == true)
        }
      } catch {
        let normalized = Self.normalizeError(error)
        let cancelled =
          normalized == .cancelled || Task.isCancelled || self.cancellingKinds.contains(kind)
        self.clearOperationSlot(for: kind)
        if !self.isTerminating {
          if cancelled {
            self.noticeByKind[kind] = .cancelled
          } else {
            self.recordedErrors[kind] = RecordedError(
              error: normalized, expiresOnAvailability: autoExpireErrorOnAvailability)
          }
          if isInstall {
            _ = self.notifyAvailabilityChange([kind], replacedInstallation: false)
          }
        }
      }
      if !self.hasActiveOperations {
        self.onOperationsBecameIdle?()
      }
      self.onMilestoneChange?()
    }
    operations[kind] = Operation(isInstall: isInstall, task: task)
  }

  private func prepareOperationSlot(for kind: HarnessAgentKind) {
    activeOperationKinds.insert(kind)
    cancellingKinds.remove(kind)
    recordedErrors[kind] = nil
    noticeByKind[kind] = nil
    progressByKind[kind] = nil
  }

  @discardableResult
  private func clearOperationSlot(for kind: HarnessAgentKind) -> Operation? {
    activeOperationKinds.remove(kind)
    cancellingKinds.remove(kind)
    progressByKind[kind] = nil
    return operations.removeValue(forKey: kind)
  }

  private func syncProgress(for kind: HarnessAgentKind) {
    progressByKind[kind] = manager.latestProgress(for: kind)
  }

  private static func normalizeError(_ error: Error) -> HarnessAdapterError {
    if let adapterError = error as? HarnessAdapterError { return adapterError }
    if error is CancellationError { return .cancelled }
    return .ioFailure(error.localizedDescription)
  }
}

extension HarnessAdapterCoordinator {
  func consumeResult(for kind: HarnessAgentKind) {
    noticeByKind[kind] = nil
    recordedErrors[kind] = nil
  }

  func consumeResultIfMatching(
    for kind: HarnessAgentKind,
    notice: Notice?,
    error: HarnessAdapterError?
  ) {
    if let notice, noticeByKind[kind] == notice {
      noticeByKind[kind] = nil
    }
    if let error, recordedErrors[kind]?.error == error {
      recordedErrors[kind] = nil
    }
  }

  func consumeRegistryErrorIfMatching(_ error: HarnessAdapterError?) {
    guard let error, registryError == error else { return }
    registryError = nil
  }

  func clearError(for kind: HarnessAgentKind) {
    guard recordedErrors.removeValue(forKey: kind) != nil else { return }
    onMilestoneChange?()
  }

  func expireResolvedErrorIfNeeded(for kind: HarnessAgentKind, isAvailable: Bool) {
    guard isAvailable, recordedErrors[kind]?.expiresOnAvailability == true else { return }
    recordedErrors[kind] = nil
  }

  #if DEBUG
    func applyPreviewState(
      registrySnapshot: HarnessRegistrySnapshot? = nil,
      isFetchingRegistry: Bool = false,
      registryError: HarnessAdapterError? = nil,
      activeOperationKinds: Set<HarnessAgentKind> = [],
      progressByKind: [HarnessAgentKind: HarnessAdapterProgress] = [:],
      errorByKind: [HarnessAgentKind: HarnessAdapterError] = [:],
      noticeByKind: [HarnessAgentKind: Notice] = [:]
    ) {
      self.registrySnapshot = registrySnapshot
      self.isFetchingRegistry = isFetchingRegistry
      self.registryError = registryError
      self.activeOperationKinds = activeOperationKinds
      self.progressByKind = progressByKind
      self.recordedErrors = errorByKind.mapValues {
        RecordedError(error: $0, expiresOnAvailability: false)
      }
      self.noticeByKind = noticeByKind
      onMilestoneChange?()
    }
  #endif
}
