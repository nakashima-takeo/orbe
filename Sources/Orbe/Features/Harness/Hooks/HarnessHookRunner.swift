import Foundation

@MainActor
final class HarnessHookRunner {
  enum Lane: String, Sendable {
    case frequent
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

  struct Launch: Sendable {
    let conversationId: String
    let event: HarnessHookEvent
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let directory: String
    let stdin: Data
    let pluginPackages: HarnessPluginPackageLease?
  }

  private final class ProcessBox: @unchecked Sendable {
    let process: BackgroundProcess
    init(_ process: BackgroundProcess) { self.process = process }
  }

  private struct ActiveRun {
    let conversationId: String
    let pluginPackages: HarnessPluginPackageLease?
    let stopSync: @Sendable () -> Void
    let completionTask: Task<BackgroundProcess.Outcome, Never>
  }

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
  let logSink: @Sendable (LogEntry) -> Void
  private(set) var isTerminating = false
  private var activeRuns: [UUID: ActiveRun] = [:]
  private var activeResolutions: [UUID: Resolution] = [:]
  private var lanes: [Lane: LaneState] = [:]
  private var conversationWaiters: [ConversationWaiter] = []

  init(
    limits: Limits = .standard,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    logSink: @escaping @Sendable (LogEntry) -> Void = { HarnessHookRunner.defaultLog($0) }
  ) {
    self.limits = limits
    self.pathProvider = pathProvider
    self.logSink = logSink
  }

  var hasActiveRuns: Bool {
    !activeRuns.isEmpty || !activeResolutions.isEmpty
      || lanes.values.contains { !$0.queue.isEmpty }
  }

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

  func markTerminating() {
    isTerminating = true
    for lane in lanes.keys { lanes[lane]?.queue.removeAll() }
    for resolution in activeResolutions.values { resolution.task.cancel() }
    for run in activeRuns.values { run.stopSync() }
    resumeConversationWaiters()
  }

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
      logSink(.dropped(event: launch.event, lane: lane))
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
        if outcome.ending != .exited(0), outcome.ending != .stopped {
          self.logSink(
            .ended(
              event: launch.event, command: Self.commandName(launch.executable),
              ending: outcome.ending))
        }
      }
      onFinish?()
      self?.resumeConversationWaiters()
      return outcome
    }
    let run = ActiveRun(
      conversationId: launch.conversationId, pluginPackages: launch.pluginPackages,
      stopSync: { box.process.stopSignalSync() }, completionTask: completionTask)
    activeRuns[id] = run
    return run
  }
}
