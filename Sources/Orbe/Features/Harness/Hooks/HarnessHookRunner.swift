import Foundation

/// 全会話のフック子プロセスを 1 つの台帳で追跡する実行器。`HarnessRuntime` が 1 つだけ所有する。
///
/// カタログの解決・`PATH` の解決・標準入力の構築はバックグラウンドスレッドで行い、メインスレッドではファイルを読まない。子は
/// `BackgroundProcess` で専用のプロセスグループで起動し、時間・出力量の上限で打ち切る。非ブロックのイベントは実行枠ごとに
/// 並行数と保留数の上限を設け、超えた分は捨てる（会話の進行を止めない）。`PermissionRequest` はこの上限と独立に、要求ごとに
/// ハンドラを直列で実行する。終了処理が始まった後は何も起動しない。失敗・破棄・`deny` はアプリログへ 1 行で記録する。
@MainActor
final class HarnessHookRunner {
  /// 非ブロックのイベントの実行枠。頻度の高いツール完了のフックが、会話の節目のフックを締め出さないよう分ける。
  enum Lane: String, Sendable {
    /// `PostToolUse`。
    case frequent
    /// `SessionStart`・`UserPromptSubmit`・`Stop`・`SessionEnd`。
    case milestone

    init(_ notification: HarnessHookNotification) {
      switch notification {
      case .postToolUse: self = .frequent
      case .sessionStart, .userPromptSubmit, .stop, .sessionEnd: self = .milestone
      }
    }
  }

  struct LaneLimits: Sendable {
    var maxConcurrent: Int
    var maxQueued: Int
  }

  struct Limits: Sendable {
    var nonBlockingTimeout: TimeInterval = 30
    var permissionTimeout: TimeInterval = 30
    var maxStdoutBytes = 1_048_576
    var maxStderrBytes = 4_096
    var maxStdinBytes = HarnessHookPayload.maxStdinBytes
    var frequent = LaneLimits(maxConcurrent: 4, maxQueued: 48)
    var milestone = LaneLimits(maxConcurrent: 4, maxQueued: 32)

    static let standard = Limits()

    subscript(lane: Lane) -> LaneLimits {
      switch lane {
      case .frequent: frequent
      case .milestone: milestone
      }
    }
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
    let conversationId: String
    let event: HarnessHookEvent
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
    let conversationId: String
    let stopSync: @Sendable () -> Void
    let completionTask: Task<BackgroundProcess.Outcome, Never>
  }

  /// 起動の準備をしている途中の処理。
  private struct Resolution {
    let conversationId: String
    let task: Task<Void, Never>
  }

  private struct ConversationWaiter {
    let conversationId: String
    let continuation: CheckedContinuation<Void, Never>
  }

  private struct LaneState {
    var running = 0
    var queue: [Launch] = []
  }

  private let limits: Limits
  let pathProvider: @Sendable () -> String
  let logSink: @Sendable (String) -> Void
  private(set) var isTerminating = false
  private var activeRuns: [UUID: ActiveRun] = [:]
  private var activeResolutions: [UUID: Resolution] = [:]
  private var lanes: [Lane: LaneState] = [:]
  private var conversationWaiters: [ConversationWaiter] = []

  init(
    limits: Limits = .standard,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    logSink: @escaping @Sendable (String) -> Void = { NSLog("%@", $0) }
  ) {
    self.limits = limits
    self.pathProvider = pathProvider
    self.logSink = logSink
  }

  var hasActiveRuns: Bool {
    !activeRuns.isEmpty || !activeResolutions.isEmpty
      || lanes.values.contains { !$0.queue.isEmpty }
  }

  /// 非ブロックのイベントを発火する。結果は待たず、失敗は会話へ返さずアプリログへ記録する。
  func emit(
    _ notification: HarnessHookNotification, context: HarnessHookSessionContext,
    source: HarnessHookResolutionSource
  ) {
    guard !isTerminating, !source.isEmpty else { return }
    let maxStdinBytes = limits.maxStdinBytes
    let conversationId = context.conversationId
    let resolution = prepare(
      source, conversationId: conversationId, event: notification.event
    ) {
      HarnessHookPayload.stdin(for: notification, context: context, maxBytes: maxStdinBytes)
    }
    let lane = Lane(notification)
    let id = UUID()
    let task = Task { [weak self] in
      let launches = await resolution.value
      guard let self else { return }
      self.activeResolutions.removeValue(forKey: id)
      if !self.isTerminating, !Task.isCancelled {
        for launch in launches { self.enqueue(launch, lane: lane) }
      }
      self.resumeConversationWaiters()
    }
    activeResolutions[id] = Resolution(conversationId: conversationId, task: task)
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
    let resolution = prepare(
      source, conversationId: context.conversationId, event: .permissionRequest
    ) {
      HarnessHookPayload.stdin(forPermission: payload, context: context, maxBytes: maxStdinBytes)
    }
    let resolutionId = UUID()
    activeResolutions[resolutionId] = Resolution(
      conversationId: context.conversationId, task: Task { _ = await resolution.value })
    let launches = await resolution.value
    activeResolutions.removeValue(forKey: resolutionId)
    defer { resumeConversationWaiters() }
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
      let output = HarnessHookPayload.permissionOutput(from: outcome)
      record(output)
      switch output.decision {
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
    for lane in lanes.keys { lanes[lane]?.queue.removeAll() }
    for resolution in activeResolutions.values { resolution.task.cancel() }
    for run in activeRuns.values { run.stopSync() }
    resumeConversationWaiters()
  }

  /// 1 つの会話の、実行中と順番待ちのフックがすべて終わるまで待つ。
  func waitForHooks(ofConversation id: String) async {
    guard hasHooks(ofConversation: id) else { return }
    await withCheckedContinuation {
      conversationWaiters.append(ConversationWaiter(conversationId: id, continuation: $0))
    }
  }

  private func hasHooks(ofConversation id: String) -> Bool {
    activeRuns.values.contains { $0.conversationId == id }
      || activeResolutions.values.contains { $0.conversationId == id }
      || lanes.values.contains { $0.queue.contains { $0.conversationId == id } }
  }

  private func resumeConversationWaiters() {
    let finished = conversationWaiters.filter { !hasHooks(ofConversation: $0.conversationId) }
    conversationWaiters.removeAll { !hasHooks(ofConversation: $0.conversationId) }
    for waiter in finished { waiter.continuation.resume() }
  }

  /// `markTerminating()` の後、解決中の処理と全プロセスの回収が終わるまで待つ。
  func cancelAllAndWait() async {
    markTerminating()
    while !activeResolutions.isEmpty || !activeRuns.isEmpty {
      for (id, resolution) in activeResolutions {
        await resolution.task.value
        activeResolutions.removeValue(forKey: id)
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

  private func enqueue(_ launch: Launch, lane: Lane) {
    guard lanes[lane, default: LaneState()].queue.count < limits[lane].maxQueued else {
      log(launch.event, "dropped: \(lane.rawValue) queue is full")
      return
    }
    lanes[lane, default: LaneState()].queue.append(launch)
    drain(lane)
  }

  private func drain(_ lane: Lane) {
    let maxConcurrent = limits[lane].maxConcurrent
    while !isTerminating, let state = lanes[lane], state.running < maxConcurrent,
      let launch = state.queue.first
    {
      lanes[lane]?.queue.removeFirst()
      let started = startRun(launch, timeout: limits.nonBlockingTimeout) { [weak self] in
        guard let self else { return }
        self.lanes[lane]?.running -= 1
        self.drain(lane)
      }
      if started != nil { lanes[lane]?.running += 1 }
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
          stdout: .init(limit: limits.maxStdoutBytes, overflowStops: true),
          stderr: .init(limit: limits.maxStderrBytes, overflowStops: false, retention: .tail))))
    let id = UUID()
    let completionTask = Task { [weak self] in
      let outcome = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: box.process.run())
        }
      }
      if let self {
        self.activeRuns.removeValue(forKey: id)
        if let ending = Self.describe(outcome.ending) {
          self.log(launch.event, "\(Self.commandLabel(launch.executable)) \(ending)")
        }
      }
      onFinish?()
      self?.resumeConversationWaiters()
      return outcome
    }
    let run = ActiveRun(
      conversationId: launch.conversationId, stopSync: { box.process.stopSignalSync() },
      completionTask: completionTask)
    activeRuns[id] = run
    return run
  }
}
