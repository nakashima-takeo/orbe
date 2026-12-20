import Foundation

/// 全会話のフック子プロセスを 1 つの台帳で追跡する実行器。`HarnessRuntime` が 1 つだけ所有する。
///
/// カタログの解決・`PATH` の解決・標準入力の構築はバックグラウンドスレッドで行い、メインスレッドではファイルを読まない。子は
/// `BackgroundProcess` で専用のプロセスグループで起動し、時間・出力量の上限で打ち切る。非ブロックのイベントは並行数と
/// 保留数に上限を設け、超えた分は捨てる（会話の進行を止めない）。`PermissionRequest` はこの上限と独立に、要求ごとにハンドラを
/// 直列で実行する。終了処理が始まった後は何も起動しない。
@MainActor
final class HarnessHookRunner {
  struct Limits: Sendable {
    var nonBlockingTimeout: TimeInterval = 30
    var permissionTimeout: TimeInterval = 30
    var maxStdoutBytes = 1_048_576
    var maxStderrBytes = 4_096
    var maxStdinBytes = HarnessHookPayload.maxStdinBytes
    var maxConcurrentNonBlocking = 8
    var maxQueuedNonBlocking = 64

    static let standard = Limits()
  }

  /// `PermissionRequest` の評価を取り消すためのトークン。どのスレッドからでも取り消せ、取消時に実行中の子へ SIGTERM を送る。
  final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [UUID: @Sendable () -> Void] = [:]

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
      let pending = lock.withLock { () -> [@Sendable () -> Void] in
        guard !cancelled else { return [] }
        cancelled = true
        defer { handlers.removeAll() }
        return Array(handlers.values)
      }
      for handler in pending { handler() }
    }

    /// 取消時に呼ぶ処理を登録する。取消済みならその場で呼ぶ。戻り値は登録を解除する処理。
    func onCancel(_ handler: @escaping @Sendable () -> Void) -> () -> Void {
      let id = UUID()
      let registered = lock.withLock { () -> Bool in
        guard !cancelled else { return false }
        handlers[id] = handler
        return true
      }
      guard registered else {
        handler()
        return {}
      }
      return { [weak self] in
        guard let self else { return }
        _ = self.lock.withLock { self.handlers.removeValue(forKey: id) }
      }
    }
  }

  /// 起動の準備が済んだ子プロセス 1 件。
  struct Launch: Sendable {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let directory: String
    let stdin: Data
  }

  private final class ProcessBox: @unchecked Sendable {
    let process: BackgroundProcess
    init(_ process: BackgroundProcess) { self.process = process }
  }

  private struct ActiveRun {
    let stopSync: @Sendable () -> Void
    let completionTask: Task<BackgroundProcess.Outcome, Never>
  }

  private let limits: Limits
  private let pathProvider: @Sendable () -> String
  private(set) var isTerminating = false
  private var activeRuns: [UUID: ActiveRun] = [:]
  private var activeResolutionTasks: [UUID: Task<Void, Never>] = [:]
  private var nonBlockingQueue: [Launch] = []
  private var runningNonBlocking = 0

  init(
    limits: Limits = .standard,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) }
  ) {
    self.limits = limits
    self.pathProvider = pathProvider
  }

  var hasActiveRuns: Bool {
    !activeRuns.isEmpty || !activeResolutionTasks.isEmpty || !nonBlockingQueue.isEmpty
  }

  /// 非ブロックのイベントを発火する。結果は待たず、失敗はすべて無視する。
  func emit(
    _ notification: HarnessHookNotification, context: HarnessHookSessionContext,
    source: HarnessHookResolutionSource
  ) {
    guard !isTerminating, !source.isEmpty else { return }
    let maxStdinBytes = limits.maxStdinBytes
    let resolution = Self.prepare(
      source, event: notification.event, pathProvider: pathProvider
    ) {
      HarnessHookPayload.stdin(for: notification, context: context, maxBytes: maxStdinBytes)
    }
    let id = UUID()
    activeResolutionTasks[id] = Task { [weak self] in
      let launches = await resolution.value
      guard let self else { return }
      self.activeResolutionTasks.removeValue(forKey: id)
      guard !self.isTerminating, !Task.isCancelled else { return }
      for launch in launches { self.enqueueNonBlocking(launch) }
    }
  }

  /// 有効なハンドラを決まった順に直列で実行する。`deny` があれば以降を起動せず拒否で確定し、`allow` は残りの
  /// ハンドラが `deny` を返さないことを確かめてから確定する。取消・終了時は先行ハンドラの結果を捨てる。
  func evaluatePermission(
    _ payload: HarnessHookPermissionPayload, context: HarnessHookSessionContext,
    source: HarnessHookResolutionSource, token: CancellationToken
  ) async -> HarnessHookPermissionEvaluation {
    if let interruption = interruption(token) { return interruption }
    guard !source.isEmpty else { return .decided(.delegate) }
    let maxStdinBytes = limits.maxStdinBytes
    let resolution = Self.prepare(
      source, event: .permissionRequest, pathProvider: pathProvider
    ) {
      HarnessHookPayload.stdin(forPermission: payload, context: context, maxBytes: maxStdinBytes)
    }
    let resolutionId = UUID()
    activeResolutionTasks[resolutionId] = Task { _ = await resolution.value }
    let launches = await resolution.value
    activeResolutionTasks.removeValue(forKey: resolutionId)
    var sawAllow = false
    for launch in launches {
      if let interruption = interruption(token) { return interruption }
      guard let run = startRun(launch, timeout: limits.permissionTimeout) else {
        return interruption(token) ?? .terminating
      }
      let unregister = token.onCancel(run.stopSync)
      let outcome = await withTaskCancellationHandler {
        await run.completionTask.value
      } onCancel: {
        run.stopSync()
      }
      unregister()
      if let interruption = interruption(token) { return interruption }
      switch HarnessHookPayload.permissionDecision(from: outcome) {
      case .deny: return .decided(.deny)
      case .allow: sawAllow = true
      case .delegate: break
      }
    }
    if let interruption = interruption(token) { return interruption }
    return .decided(sawAllow ? .allow : .delegate)
  }

  /// 以後の起動を不可逆に止め、保留を捨て、実行中の子へ SIGTERM を同期で送る。
  func markTerminating() {
    isTerminating = true
    nonBlockingQueue.removeAll()
    for task in activeResolutionTasks.values { task.cancel() }
    for run in activeRuns.values { run.stopSync() }
  }

  /// `markTerminating()` の後、解決中の処理と全プロセスの回収が終わるまで待つ。
  func cancelAllAndWait() async {
    markTerminating()
    while !activeResolutionTasks.isEmpty || !activeRuns.isEmpty {
      for (id, task) in activeResolutionTasks {
        await task.value
        activeResolutionTasks.removeValue(forKey: id)
      }
      for run in activeRuns.values {
        _ = await run.completionTask.value
      }
    }
  }

  private func interruption(_ token: CancellationToken) -> HarnessHookPermissionEvaluation? {
    if isTerminating { return .terminating }
    if Task.isCancelled || token.isCancelled { return .cancelled }
    return nil
  }

  private func enqueueNonBlocking(_ launch: Launch) {
    guard nonBlockingQueue.count < limits.maxQueuedNonBlocking else { return }
    nonBlockingQueue.append(launch)
    drainNonBlockingQueue()
  }

  private func drainNonBlockingQueue() {
    while !isTerminating, runningNonBlocking < limits.maxConcurrentNonBlocking,
      !nonBlockingQueue.isEmpty
    {
      let launch = nonBlockingQueue.removeFirst()
      let started = startRun(launch, timeout: limits.nonBlockingTimeout) { [weak self] in
        guard let self else { return }
        self.runningNonBlocking -= 1
        self.drainNonBlockingQueue()
      }
      if started != nil { runningNonBlocking += 1 }
    }
  }

  /// 子を台帳へ登録してからバックグラウンドスレッドで起動する。台帳から外れるのは回収が終わったとき。
  private func startRun(
    _ launch: Launch, timeout: TimeInterval, onFinish: (@MainActor () -> Void)? = nil
  ) -> ActiveRun? {
    guard !isTerminating else { return nil }
    let box = ProcessBox(
      BackgroundProcess(
        BackgroundProcess.Spec(
          executable: launch.executable,
          arguments: launch.arguments,
          environment: launch.environment,
          directory: launch.directory,
          stdin: launch.stdin,
          elapsedLimit: timeout,
          idleLimit: nil,
          stdout: .collect(.init(limit: limits.maxStdoutBytes, overflowStops: true)),
          stderr: .init(limit: limits.maxStderrBytes, overflowStops: false, retention: .tail))))
    let id = UUID()
    let completionTask = Task { [weak self] in
      let outcome = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: box.process.run())
        }
      }
      self?.activeRuns.removeValue(forKey: id)
      onFinish?()
      return outcome
    }
    let run = ActiveRun(stopSync: { box.process.stopSignalSync() }, completionTask: completionTask)
    activeRuns[id] = run
    return run
  }

  /// カタログの解決・裸コマンドの `PATH` 解決・環境変数と標準入力の構築をバックグラウンドスレッドで行う。起動できない
  /// ハンドラ（裸コマンドが見つからない）は除く。
  private nonisolated static func prepare(
    _ source: HarnessHookResolutionSource, event: HarnessHookEvent,
    pathProvider: @escaping @Sendable () -> String, stdin: @escaping @Sendable () -> Data
  ) -> Task<[Launch], Never> {
    Task.detached(priority: .utility) {
      let hooks = source.resolve(event)
      guard !hooks.isEmpty else { return [] }
      let path = pathProvider()
      let input = stdin()
      var base = HarnessProcess.sanitizedEnvironment(from: nil)
      base["PATH"] = path
      return hooks.compactMap { hook in
        let executable: String
        switch hook.command {
        case .packageRelative(let resolvedPath, _):
          executable = resolvedPath
        case .absolutePath(let absolute):
          executable = absolute
        case .bareCommand(let name):
          guard let resolved = HarnessProcess.resolveExecutable(name, path: path) else {
            return nil
          }
          executable = resolved
        }
        var environment = base
        environment["PLUGIN_ROOT"] = hook.pluginRootPath
        return Launch(
          executable: executable, arguments: hook.args, environment: environment,
          directory: hook.pluginRootPath, stdin: input)
      }
    }
  }
}
