import Foundation
import Observation

/// アプリ全体寿命で `HarnessAdapterManager` の操作実行・進捗観測・公式 Registry スナップショット保持・
/// 完了時通知・終了ガード合流を一元所有するコーディネータ。
/// 初期化・起動・パレット開封時には外部通信を行わず、ユーザー明示操作でのみ `fetchRegistry()` 等を起動する。
@MainActor
@Observable
final class HarnessAdapterCoordinator {
  enum OperationKind: Equatable {
    case install
    case update
    case uninstall
  }

  enum Notice: Equatable {
    case installed(HarnessSemVer, autoRetried: Bool)
    case updated(HarnessSemVer, autoRetried: Bool)
    case uninstalled
    case cancelled
  }

  let manager: HarnessAdapterManager
  @ObservationIgnored private let isKindInUseProvider: @MainActor (HarnessAgentKind) -> Bool

  private(set) var registrySnapshot: HarnessRegistrySnapshot?
  private(set) var isFetchingRegistry = false
  private(set) var isCancellingRegistryFetch = false
  private(set) var registryError: HarnessAdapterError?
  private(set) var operationByKind: [HarnessAgentKind: OperationKind] = [:]
  private(set) var cancellingKinds: Set<HarnessAgentKind> = []
  private(set) var progressByKind: [HarnessAgentKind: HarnessAdapterProgress] = [:]
  private(set) var errorByKind: [HarnessAgentKind: HarnessAdapterError] = [:]
  private(set) var noticeByKind: [HarnessAgentKind: Notice] = [:]
  private(set) var isTerminating = false

  @ObservationIgnored var onAdapterAvailable: (@MainActor (HarnessAgentKind) -> Bool)?
  @ObservationIgnored var onMilestoneChange: (@MainActor () -> Void)?
  @ObservationIgnored private var fetchTask: Task<Void, Never>?
  @ObservationIgnored private var operationTasks: [HarnessAgentKind: Task<Void, Never>] = [:]

  init(
    manager: HarnessAdapterManager,
    isKindInUse: @escaping @MainActor (HarnessAgentKind) -> Bool
  ) {
    self.manager = manager
    self.isKindInUseProvider = isKindInUse
    manager.onStateChange = { [weak self] kind in
      self?.syncProgress(for: kind)
    }
  }

  var hasPendingWork: Bool {
    fetchTask != nil || !operationTasks.isEmpty
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    isKindInUseProvider(kind)
  }

  func isOperationActive(for kind: HarnessAgentKind) -> Bool {
    operationByKind[kind] != nil || operationTasks[kind] != nil
      || manager.isOperationInProgress(for: kind)
  }

  func fetchRegistry() {
    guard !isTerminating, fetchTask == nil else { return }
    isFetchingRegistry = true
    isCancellingRegistryFetch = false
    registryError = nil
    fetchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let snapshot = try await self.manager.fetchRegistry()
        if !self.isCancellingRegistryFetch && !Task.isCancelled {
          self.registrySnapshot = snapshot
          self.registryError = nil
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
    }
    onMilestoneChange?()
  }

  func cancelRegistryFetch() {
    guard let task = fetchTask, !isCancellingRegistryFetch else { return }
    isCancellingRegistryFetch = true
    task.cancel()
    onMilestoneChange?()
  }

  func install(kind: HarnessAgentKind) {
    startInstallOrUpdate(kind: kind, isUpdate: false)
  }

  func update(kind: HarnessAgentKind) {
    startInstallOrUpdate(kind: kind, isUpdate: true)
  }

  func uninstall(kind: HarnessAgentKind) {
    guard !isTerminating, !isOperationActive(for: kind) else { return }
    prepareOperationSlot(for: kind, operation: .uninstall)
    operationTasks[kind] = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let removed = try await self.manager.uninstall(kind)
        self.clearOperationSlot(for: kind)
        if removed {
          self.noticeByKind[kind] = .uninstalled
        }
      } catch {
        let normalized = Self.normalizeError(error)
        let cancelled =
          normalized == .cancelled || Task.isCancelled || self.cancellingKinds.contains(kind)
        self.clearOperationSlot(for: kind)
        if cancelled {
          self.noticeByKind[kind] = .cancelled
        } else {
          self.errorByKind[kind] = normalized
        }
      }
      self.onMilestoneChange?()
    }
    onMilestoneChange?()
  }

  func cancel(kind: HarnessAgentKind) {
    guard isOperationActive(for: kind), !cancellingKinds.contains(kind) else { return }
    cancellingKinds.insert(kind)
    manager.cancel(kind: kind)
    operationTasks[kind]?.cancel()
    onMilestoneChange?()
  }

  func markTerminating() {
    isTerminating = true
  }

  func cancelAll() {
    markTerminating()
    fetchTask?.cancel()
    for task in operationTasks.values {
      task.cancel()
    }
    manager.cancelAll()
  }

  func cancelAllAndWait() async {
    cancelAll()
    if let pendingFetch = fetchTask {
      await pendingFetch.value
    }
    for task in Array(operationTasks.values) {
      await task.value
    }
    await manager.cancelAllAndWait()
  }

  private func startInstallOrUpdate(kind: HarnessAgentKind, isUpdate: Bool) {
    guard !isTerminating, !isOperationActive(for: kind),
      let entry = registrySnapshot?.entry(for: kind)
    else { return }
    prepareOperationSlot(for: kind, operation: isUpdate ? .update : .install)
    operationTasks[kind] = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let manifest =
          isUpdate
          ? try await self.manager.update(using: entry)
          : try await self.manager.install(entry)
        self.clearOperationSlot(for: kind)
        if !self.isTerminating {
          let retried = self.onAdapterAvailable?(kind) ?? false
          self.noticeByKind[kind] =
            isUpdate
            ? .updated(manifest.version, autoRetried: retried)
            : .installed(manifest.version, autoRetried: retried)
        }
      } catch {
        let normalized = Self.normalizeError(error)
        let cancelled =
          normalized == .cancelled || Task.isCancelled || self.cancellingKinds.contains(kind)
        self.clearOperationSlot(for: kind)
        if cancelled {
          self.noticeByKind[kind] = .cancelled
        } else {
          self.errorByKind[kind] = normalized
        }
      }
      self.onMilestoneChange?()
    }
    onMilestoneChange?()
  }

  private func prepareOperationSlot(for kind: HarnessAgentKind, operation: OperationKind) {
    operationByKind[kind] = operation
    cancellingKinds.remove(kind)
    errorByKind[kind] = nil
    noticeByKind[kind] = nil
    progressByKind[kind] = nil
  }

  private func clearOperationSlot(for kind: HarnessAgentKind) {
    operationByKind[kind] = nil
    cancellingKinds.remove(kind)
    progressByKind[kind] = nil
    operationTasks[kind] = nil
  }

  private func syncProgress(for kind: HarnessAgentKind) {
    progressByKind[kind] = manager.latestProgress(for: kind)
    if operationTasks[kind] == nil, !manager.isOperationInProgress(for: kind),
      cancellingKinds.remove(kind) != nil
    {
      onMilestoneChange?()
    }
  }

  private static func normalizeError(_ error: Error) -> HarnessAdapterError {
    if let adapterError = error as? HarnessAdapterError { return adapterError }
    if error is CancellationError { return .cancelled }
    return .ioFailure(error.localizedDescription)
  }

  #if DEBUG
    func applyPreviewState(
      registrySnapshot: HarnessRegistrySnapshot? = nil,
      isFetchingRegistry: Bool = false,
      registryError: HarnessAdapterError? = nil,
      operationByKind: [HarnessAgentKind: OperationKind] = [:],
      progressByKind: [HarnessAgentKind: HarnessAdapterProgress] = [:],
      errorByKind: [HarnessAgentKind: HarnessAdapterError] = [:],
      noticeByKind: [HarnessAgentKind: Notice] = [:]
    ) {
      self.registrySnapshot = registrySnapshot
      self.isFetchingRegistry = isFetchingRegistry
      self.registryError = registryError
      self.operationByKind = operationByKind
      self.progressByKind = progressByKind
      self.errorByKind = errorByKind
      self.noticeByKind = noticeByKind
      onMilestoneChange?()
    }
  #endif
}
