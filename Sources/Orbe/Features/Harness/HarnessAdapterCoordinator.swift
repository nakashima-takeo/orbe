import Foundation
import Observation

/// アプリ全体寿命で `HarnessAdapterManager` の操作実行・進捗観測・公式 Registry スナップショット保持・
/// 完了時通知・終了ガード合流を一元所有するコーディネータ。
/// 初期化・起動・パレット開封時には外部通信を行わず、ユーザー明示操作でのみ `fetchRegistry()` 等を起動する。
@MainActor
@Observable
final class HarnessAdapterCoordinator {
  enum Notice: Equatable {
    case installed(HarnessSemVer, autoRetried: Bool)
    case updated(HarnessSemVer, autoRetried: Bool)
    case uninstalled(autoRetried: Bool)
    case cancelled
  }

  private struct RecordedError {
    let error: HarnessAdapterError
    let expiresOnAvailability: Bool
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

  @ObservationIgnored var onAdapterAvailable: (@MainActor (HarnessAgentKind) -> Bool)?
  @ObservationIgnored var onOperationsBecameIdle: (@MainActor () -> Void)?
  @ObservationIgnored var onMilestoneChange: (@MainActor () -> Void)?
  @ObservationIgnored private var fetchTask: Task<Void, Never>?
  @ObservationIgnored private var operationTasks: [HarnessAgentKind: Task<Void, Never>] = [:]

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
    fetchTask != nil || !operationTasks.isEmpty
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    manager.isKindInUse(kind)
  }

  func isOperationActive(for kind: HarnessAgentKind) -> Bool {
    activeOperationKinds.contains(kind)
  }

  /// 詳細面からの離脱時に該当 CLI の通知・操作エラーを消費する（遷移側で再描画するため `onMilestoneChange` は発火しない）。
  func consumeResult(for kind: HarnessAgentKind) {
    noticeByKind[kind] = nil
    recordedErrors[kind] = nil
  }

  /// 3 段目からの直接離脱時に、2 段目で表示済みだった結果と一致する項目だけを消費する（`onMilestoneChange` は発火しない）。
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

  /// サブパレット離脱時に、一覧・詳細面で表示済みだった Registry 取得エラーと一致する場合だけ消費する（`onMilestoneChange` は発火しない）。
  func consumeRegistryErrorIfMatching(_ error: HarnessAdapterError?) {
    guard let error, registryError == error else { return }
    registryError = nil
  }

  /// カスタムコマンド保存・解除時に該当 CLI の操作エラーを消去する（開中バナーの即時反映のため変更時のみ `onMilestoneChange` を発火する）。
  func clearError(for kind: HarnessAgentKind) {
    guard recordedErrors.removeValue(forKey: kind) != nil else { return }
    onMilestoneChange?()
  }

  /// 描画時の状態検査で自動失効対象の操作エラーを回収する（描画途中の再入を防ぐため `onMilestoneChange` は発火しない）。
  func expireResolvedErrorIfNeeded(for kind: HarnessAgentKind, isAvailable: Bool) {
    guard isAvailable, recordedErrors[kind]?.expiresOnAvailability == true else { return }
    recordedErrors[kind] = nil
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

  func install(kind: HarnessAgentKind, wasUnavailable: Bool = true) {
    startInstallOrUpdate(kind: kind, isUpdate: false, autoExpireErrorOnAvailability: wasUnavailable)
  }

  func update(kind: HarnessAgentKind) {
    startInstallOrUpdate(kind: kind, isUpdate: true, autoExpireErrorOnAvailability: false)
  }

  func uninstall(kind: HarnessAgentKind) {
    guard !isTerminating, !isOperationActive(for: kind) else { return }
    let manager = self.manager
    runOperation(
      kind: kind,
      work: { try await manager.uninstall(kind) },
      onSuccess: { [weak self] removed in
        guard let self, removed else { return }
        let retried = self.onAdapterAvailable?(kind) ?? false
        self.noticeByKind[kind] = .uninstalled(autoRetried: retried)
      })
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

  private func startInstallOrUpdate(
    kind: HarnessAgentKind,
    isUpdate: Bool,
    autoExpireErrorOnAvailability: Bool
  ) {
    guard !isTerminating, !isOperationActive(for: kind),
      let entry = registrySnapshot?.entry(for: kind)
    else { return }
    let manager = self.manager
    runOperation(
      kind: kind,
      autoExpireErrorOnAvailability: autoExpireErrorOnAvailability,
      work: {
        isUpdate
          ? try await manager.update(using: entry)
          : try await manager.install(entry)
      },
      onSuccess: { [weak self] manifest in
        guard let self else { return }
        let retried = self.onAdapterAvailable?(kind) ?? false
        self.noticeByKind[kind] =
          isUpdate
          ? .updated(manifest.version, autoRetried: retried)
          : .installed(manifest.version, autoRetried: retried)
      })
  }

  private func runOperation<T: Sendable>(
    kind: HarnessAgentKind,
    autoExpireErrorOnAvailability: Bool = false,
    work: @escaping @MainActor () async throws -> T,
    onSuccess: @escaping @MainActor (T) -> Void
  ) {
    prepareOperationSlot(for: kind)
    operationTasks[kind] = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let result = try await work()
        self.clearOperationSlot(for: kind)
        if !self.isTerminating {
          onSuccess(result)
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
        }
      }
      if !self.hasActiveOperations {
        self.onOperationsBecameIdle?()
      }
      self.onMilestoneChange?()
    }
    onMilestoneChange?()
  }

  private func prepareOperationSlot(for kind: HarnessAgentKind) {
    activeOperationKinds.insert(kind)
    cancellingKinds.remove(kind)
    recordedErrors[kind] = nil
    noticeByKind[kind] = nil
    progressByKind[kind] = nil
  }

  private func clearOperationSlot(for kind: HarnessAgentKind) {
    activeOperationKinds.remove(kind)
    cancellingKinds.remove(kind)
    progressByKind[kind] = nil
    operationTasks[kind] = nil
  }

  private func syncProgress(for kind: HarnessAgentKind) {
    progressByKind[kind] = manager.latestProgress(for: kind)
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
