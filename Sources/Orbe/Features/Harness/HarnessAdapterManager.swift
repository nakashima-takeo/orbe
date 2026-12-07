import Foundation

/// 公式 ACP Registry 取得と管理導入アダプタの導入・更新・削除を統括する `@MainActor` マネージャ。
/// `kind` 単位直列排他・構造化キャンセル合流（後片付け完了後に復帰）・単調進捗通知を担う。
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
    let now: @Sendable () -> Date
  }

  struct Emitter: Sendable {
    let kind: HarnessAgentKind
    let emitChunk: @Sendable (HarnessAdapterProgress.Phase) -> Void
    let emitBoundary: @Sendable (HarnessAdapterProgress.Phase) async -> Void
  }

  private struct ActiveOperation {
    let token: UInt64
    let cancel: () -> Void
    let finished: Task<Void, Never>
    let onProgress: (@MainActor (HarnessAdapterProgress) -> Void)?
  }

  private struct ActiveRegistryFetch {
    let token: UInt64
    let cancel: () -> Void
    let finished: Task<Void, Never>
  }

  private final class ResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?

    func set(_ value: Result<T, Error>) { lock.withLock { result = value } }
    func get() -> Result<T, Error>? { lock.withLock { result } }
  }

  private let deps: Dependencies
  private var tokenSequence: UInt64 = 0
  private var activeOperations: [HarnessAgentKind: ActiveOperation] = [:]
  private var activeRegistryFetches: [UInt64: ActiveRegistryFetch] = [:]
  private var latestProgressByKind: [HarnessAgentKind: HarnessAdapterProgress] = [:]

  /// 開始・進捗更新・完了・失敗・取消のすべてで発火する単一の観察口。
  var onStateChange: (@MainActor (HarnessAgentKind) -> Void)?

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
      now: now
    )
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
    let box = ResultBox<HarnessRegistrySnapshot>()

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
      let outcome = await worker.value
      box.set(outcome)
      self?.activeRegistryFetches.removeValue(forKey: token)
    }

    activeRegistryFetches[token] = ActiveRegistryFetch(
      token: token, cancel: { worker.cancel() }, finished: finished)

    await withTaskCancellationHandler {
      await finished.value
    } onCancel: {
      worker.cancel()
    }

    guard let result = box.get() else { throw HarnessAdapterError.cancelled }
    return try result.get()
  }

  func install(
    _ entry: HarnessRegistryEntry,
    onProgress: (@MainActor (HarnessAdapterProgress) -> Void)? = nil
  ) async throws -> HarnessManagedAdapterManifest {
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
    let deps = self.deps
    return try await runOperation(kind: kind, onProgress: onProgress) { emitter in
      try Task.checkCancellation()
      guard
        let root = HarnessAdapterPersistence.resolveRootLocation(
          customProvider: deps.customAdaptersFolder)
      else {
        throw HarnessAdapterError.stateDirectoryUnavailable
      }
      await emitter.emitBoundary(.removing)
      return try HarnessAdapterPersistence.uninstall(kind: kind, in: root)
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

  func cancelAllAndWait() async {
    let ops = Array(activeOperations.values)
    let fetches = Array(activeRegistryFetches.values)
    for op in ops { op.cancel() }
    for fetch in fetches { fetch.cancel() }
    for op in ops { await op.finished.value }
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
    let box = ResultBox<T>()
    let emitter = Emitter(
      kind: kind,
      emitChunk: { [weak self] phase in
        let manager = self
        Task { @MainActor in
          manager?.publishProgress(
            token: token, progress: HarnessAdapterProgress(kind: kind, phase: phase))
        }
      },
      emitBoundary: { [weak self] phase in
        let manager = self
        await MainActor.run {
          manager?.publishProgress(
            token: token, progress: HarnessAdapterProgress(kind: kind, phase: phase))
        }
      }
    )

    let worker = Task.detached(priority: .userInitiated) { () -> Result<T, Error> in
      do {
        try Task.checkCancellation()
        return .success(try await work(emitter))
      } catch {
        return .failure(Self.normalizeError(error))
      }
    }

    let finished = Task<Void, Never> { @MainActor [weak self] in
      let outcome = await worker.value
      box.set(outcome)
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

    guard let result = box.get() else { throw HarnessAdapterError.cancelled }
    return try result.get()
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
