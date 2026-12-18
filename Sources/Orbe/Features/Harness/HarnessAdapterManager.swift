import Foundation

/// 公式 ACP Registry 取得と管理導入アダプタの導入・更新・削除を統括する `@MainActor` マネージャ。
/// 種別単位に排他制御し（同一種別の重複操作は拒否し）、異なる種別は並行実行できる。
/// 構造化キャンセル合流（後片付け完了後に復帰）・単調進捗通知・未使用世代の遅延回収を担う。
@MainActor
final class HarnessAdapterManager {
  struct Dependencies: Sendable {
    let customAdaptersFolder: (@Sendable () -> URL?)?
    let transport: any HarnessAdapterHTTPTransport
    let npxRunner: any HarnessAdapterNPXRunner
    let pathProvider: @Sendable () -> String
    let baseEnvironment: [String: String]?
    let registryURL: URL
    let targetPlatform: String?
    let maxRegistryBytes: Int64
    let maxDownloadBytes: Int64
    let archiveLimits: HarnessArchiveLimits
    /// 世代切替・`uninstall`・`pruneUnusedGenerations` で旧世代回収可否を判定するコールバック。
    /// 必須契約:
    /// 1. `resolveCommand` と同一 `@MainActor` ターン内で `await` を挟まず `true` へ遷移する。
    /// 2. `.ready` に加え、起動中（`.connecting`）および終了処理中（`.closing`、プロセスグループ `killpg` と
    ///    リーダー `waitpid` 回収完了まで。`.starting` / `.stopping` / `stoppingSessions` /
    ///    `cancelReconnecting` 待ちを含む）も `true` を返す。
    /// 3. 親セッションだけでなく、同一会話内で別 CLI 種別を使う子・孫セッションも含める。
    let isKindInUse: @MainActor @Sendable (HarnessAgentKind) -> Bool
    let canMutateAdapters: @MainActor @Sendable () -> Bool
    let now: @Sendable () -> Date
  }

  struct Emitter: Sendable {
    let emitChunk: @Sendable (HarnessAdapterProgress.Phase) -> Void
    let emitBoundary: @Sendable (HarnessAdapterProgress.Phase) async throws -> Void
  }

  private struct ActiveOperation {
    let token: UInt64
    let cancel: @Sendable () -> Void
    let finished: Task<Void, Never>
    let onProgress: (@MainActor (HarnessAdapterProgress) -> Void)?
  }

  private struct ActivePrune {
    let token: UInt64
    let cancel: @Sendable () -> Void
    let finished: Task<Void, Never>
  }

  private struct ActiveRegistryFetch {
    let cancel: @Sendable () -> Void
    let finished: Task<Void, Never>
  }

  private let deps: Dependencies
  private var tokenSequence: UInt64 = 0
  private var activeOperations: [HarnessAgentKind: ActiveOperation] = [:]
  private var activePrunes: [HarnessAgentKind: ActivePrune] = [:]
  private var activeRegistryFetches: [UInt64: ActiveRegistryFetch] = [:]
  private var latestProgressByKind: [HarnessAgentKind: HarnessAdapterProgress] = [:]

  /// 開始・進捗更新・完了・失敗・取消のすべてで発火する単一の観察口。
  var onStateChange: (@MainActor (HarnessAgentKind) -> Void)?

  /// - Parameter isKindInUse: 種別ごとの稼働判定。`Dependencies.isKindInUse` の 3 条件
  ///   （`resolveCommand` と同一 `@MainActor` ターン内遷移、起動中・終了処理中を含む、子・孫セッションを含む）を満たすこと。
  init(
    adaptersFolder: (@Sendable () -> URL?)? = nil,
    transport: (any HarnessAdapterHTTPTransport)? = nil,
    npxRunner: (any HarnessAdapterNPXRunner)? = nil,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    baseEnvironment: [String: String]? = nil,
    registryURL: URL = HarnessRegistryClient.defaultRegistryURL,
    targetPlatform: String? = HarnessRegistryClient.defaultTargetPlatform,
    maxRegistryBytes: Int64 = URLSessionHarnessAdapterHTTPTransport.defaultMaxDataBytes,
    maxDownloadBytes: Int64 = URLSessionHarnessAdapterHTTPTransport.defaultMaxDownloadBytes,
    archiveLimits: HarnessArchiveLimits = .default,
    isKindInUse: @escaping @MainActor @Sendable (HarnessAgentKind) -> Bool,
    canMutateAdapters: @escaping @MainActor @Sendable () -> Bool = { true },
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.deps = Dependencies(
      customAdaptersFolder: adaptersFolder,
      transport: transport ?? HarnessAdapterHTTPTransportFactory.make(),
      npxRunner: npxRunner ?? HarnessAdapterNPXRunnerFactory.make(),
      pathProvider: pathProvider,
      baseEnvironment: baseEnvironment,
      registryURL: registryURL,
      targetPlatform: targetPlatform,
      maxRegistryBytes: maxRegistryBytes,
      maxDownloadBytes: maxDownloadBytes,
      archiveLimits: archiveLimits,
      isKindInUse: isKindInUse,
      canMutateAdapters: canMutateAdapters,
      now: now
    )
  }

  var canMutateAdapters: Bool { deps.canMutateAdapters() }

  var hasActiveTasks: Bool {
    !activeOperations.isEmpty || !activePrunes.isEmpty || !activeRegistryFetches.isEmpty
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    deps.isKindInUse(kind)
  }

  func isOperationInProgress(for kind: HarnessAgentKind) -> Bool {
    activeOperations[kind] != nil
  }

  func latestProgress(for kind: HarnessAgentKind) -> HarnessAdapterProgress? {
    latestProgressByKind[kind]
  }

  func fetchRegistry() async throws -> HarnessRegistrySnapshot {
    if Task.isCancelled { throw HarnessAdapterError.cancelled }
    let token = nextToken()
    let deps = self.deps

    let worker = Task.detached(priority: .userInitiated) {
      () -> Result<HarnessRegistrySnapshot, Error> in
      do {
        try Task.checkCancellation()
        let client = HarnessRegistryClient(
          registryURL: deps.registryURL,
          targetPlatform: deps.targetPlatform,
          maxBytes: deps.maxRegistryBytes,
          transport: deps.transport
        )
        let snapshot = try await client.fetch(now: deps.now())
        try Task.checkCancellation()
        return .success(snapshot)
      } catch {
        return .failure(Self.normalizeError(error))
      }
    }

    let finished = Task<Void, Never> { @MainActor [weak self] in
      _ = await worker.value
      self?.activeRegistryFetches.removeValue(forKey: token)
    }

    activeRegistryFetches[token] = ActiveRegistryFetch(
      cancel: { worker.cancel() }, finished: finished)

    await withTaskCancellationHandler {
      await finished.value
    } onCancel: {
      worker.cancel()
    }

    return try await worker.value.get()
  }

  func install(
    _ entry: HarnessRegistryEntry,
    onProgress: (@MainActor (HarnessAdapterProgress) -> Void)? = nil
  ) async throws -> HarnessManagedAdapterManifest {
    guard canMutateAdapters else { throw HarnessAdapterError.mutationUnavailable }
    let deps = self.deps
    return try await runOperation(kind: entry.kind, onProgress: onProgress) { emitter in
      try await Self.executeInstall(
        entry: entry, requireUpgrade: false, deps: deps, emitter: emitter)
    }
  }

  func update(
    using entry: HarnessRegistryEntry,
    onProgress: (@MainActor (HarnessAdapterProgress) -> Void)? = nil
  ) async throws -> HarnessManagedAdapterManifest {
    guard canMutateAdapters else { throw HarnessAdapterError.mutationUnavailable }
    let deps = self.deps
    return try await runOperation(kind: entry.kind, onProgress: onProgress) { emitter in
      try await Self.executeInstall(
        entry: entry, requireUpgrade: true, deps: deps, emitter: emitter)
    }
  }

  func uninstall(
    _ kind: HarnessAgentKind,
    onProgress: (@MainActor (HarnessAdapterProgress) -> Void)? = nil
  ) async throws -> Bool {
    guard canMutateAdapters else { throw HarnessAdapterError.mutationUnavailable }
    let deps = self.deps
    return try await runOperation(kind: kind, onProgress: onProgress) { emitter in
      try Task.checkCancellation()
      guard
        let root = HarnessAdapterPersistence.resolveRootLocation(
          customProvider: deps.customAdaptersFolder)
      else {
        throw HarnessAdapterError.stateDirectoryUnavailable
      }
      try await emitter.emitBoundary(.removing)
      return try await HarnessAdapterPersistence.uninstall(
        kind: kind, in: root, isKindInUse: deps.isKindInUse)
    }
  }

  /// 非稼働・非操作中の種別について、現行ポインタ以外の旧世代と孤立 `.staging` を回収する。
  /// 公開操作スロット（`isOperationInProgress` / `latestProgress` / `onStateChange`）には影響しない。
  func pruneUnusedGenerations(for kinds: [HarnessAgentKind] = HarnessAgentKind.allCases) async {
    guard canMutateAdapters, !Task.isCancelled,
      let root = HarnessAdapterPersistence.resolveRootLocation(
        customProvider: deps.customAdaptersFolder)
    else { return }

    var started: [ActivePrune] = []
    for kind in kinds {
      if Task.isCancelled { break }
      guard activeOperations[kind] == nil, activePrunes[kind] == nil, !deps.isKindInUse(kind)
      else { continue }
      let token = nextToken()
      let isKindInUse = deps.isKindInUse
      let worker = Task.detached(priority: .utility) {
        await HarnessAdapterPersistence.pruneUnusedGenerations(
          for: kind, in: root, isKindInUse: isKindInUse)
      }
      let finished = Task<Void, Never> { @MainActor [weak self] in
        await worker.value
        if self?.activePrunes[kind]?.token == token {
          self?.activePrunes.removeValue(forKey: kind)
        }
      }
      let entry = ActivePrune(token: token, cancel: { worker.cancel() }, finished: finished)
      activePrunes[kind] = entry
      started.append(entry)
    }

    let cancellations = started.map(\.cancel)
    await withTaskCancellationHandler {
      for entry in started { await entry.finished.value }
    } onCancel: {
      for cancel in cancellations { cancel() }
    }
  }

  func cancel(kind: HarnessAgentKind) {
    activeOperations[kind]?.cancel()
  }

  func cancelAndWait(kind: HarnessAgentKind) async {
    guard let op = activeOperations[kind] else { return }
    op.cancel()
    await op.finished.value
  }

  func cancelAll() {
    for op in activeOperations.values { op.cancel() }
    for prune in activePrunes.values { prune.cancel() }
    for fetch in activeRegistryFetches.values { fetch.cancel() }
  }

  func cancelAllAndWait() async {
    let ops = Array(activeOperations.values)
    let prunes = Array(activePrunes.values)
    let fetches = Array(activeRegistryFetches.values)
    cancelAll()
    for op in ops { await op.finished.value }
    for prune in prunes { await prune.finished.value }
    for fetch in fetches { await fetch.finished.value }
  }

  private func runOperation<T: Sendable>(
    kind: HarnessAgentKind,
    onProgress: (@MainActor (HarnessAdapterProgress) -> Void)?,
    work: @escaping @Sendable (Emitter) async throws -> T
  ) async throws -> T {
    guard activeOperations[kind] == nil else {
      throw HarnessAdapterError.operationInProgress(kind)
    }
    if Task.isCancelled { throw HarnessAdapterError.cancelled }

    let token = nextToken()
    let runningPrune = activePrunes[kind]
    runningPrune?.cancel()
    let pruneFinished = runningPrune?.finished

    let emitter = Emitter(
      emitChunk: { [weak self] phase in
        let manager = self
        Task { @MainActor in
          manager?.publishProgress(
            token: token, progress: HarnessAdapterProgress(kind: kind, phase: phase))
        }
      },
      emitBoundary: { [weak self] phase in
        try Task.checkCancellation()
        let manager = self
        await MainActor.run {
          manager?.publishProgress(
            token: token, progress: HarnessAdapterProgress(kind: kind, phase: phase))
        }
        try Task.checkCancellation()
      }
    )

    let worker = Task.detached(priority: .userInitiated) { () -> Result<T, Error> in
      if let pruneFinished { await pruneFinished.value }
      do {
        try Task.checkCancellation()
        return .success(try await work(emitter))
      } catch {
        return .failure(Self.normalizeError(error))
      }
    }

    let finished = Task<Void, Never> { @MainActor [weak self] in
      _ = await worker.value
      self?.finishOperation(kind: kind, token: token)
    }

    activeOperations[kind] = ActiveOperation(
      token: token,
      cancel: { worker.cancel() },
      finished: finished,
      onProgress: onProgress
    )
    latestProgressByKind.removeValue(forKey: kind)
    onStateChange?(kind)

    await withTaskCancellationHandler {
      await finished.value
    } onCancel: {
      worker.cancel()
    }

    return try await worker.value.get()
  }

  private func finishOperation(kind: HarnessAgentKind, token: UInt64) {
    guard activeOperations[kind]?.token == token else { return }
    activeOperations.removeValue(forKey: kind)
    latestProgressByKind.removeValue(forKey: kind)
    onStateChange?(kind)
  }

  private func publishProgress(token: UInt64, progress: HarnessAdapterProgress) {
    guard let op = activeOperations[progress.kind], op.token == token else { return }
    if let previous = latestProgressByKind[progress.kind],
      !progress.phase.isMonotonicAfter(previous.phase)
    {
      return
    }
    latestProgressByKind[progress.kind] = progress
    op.onProgress?(progress)
    onStateChange?(progress.kind)
  }

  private func nextToken() -> UInt64 {
    tokenSequence &+= 1
    return tokenSequence
  }

  private static nonisolated func normalizeError(_ error: Error) -> Error {
    if error is CancellationError { return HarnessAdapterError.cancelled }
    return error
  }
}

extension HarnessAdapterManager {
  /// 導入・更新・削除、または未使用世代の回収が進行中か（使用量プローブの起動可否判定に使う）。
  func isMutating(kind: HarnessAgentKind) -> Bool {
    activeOperations[kind] != nil || activePrunes[kind] != nil
  }
}
