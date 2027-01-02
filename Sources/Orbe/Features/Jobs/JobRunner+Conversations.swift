import Foundation
import OrbeJobCore

struct ConversationPolicies: Equatable {
  let approval: HarnessApprovalPolicy
  let interaction: HarnessPolicies.Interaction
  let interactionTimeoutSeconds: Int

  init(step: HarnessPolicies, job: HarnessPolicies, settings: EffectiveSettings) {
    approval =
      switch step.approval ?? job.approval {
      case .ask: .ask
      case .auto: .auto
      case .never: .never
      case nil: settings[SettingKeys.jobDefaultApprovalPolicy]
      }
    interaction =
      step.interaction ?? job.interaction ?? settings[SettingKeys.jobDefaultInteractionPolicy]
    interactionTimeoutSeconds =
      step.interactionTimeoutSeconds ?? job.interactionTimeoutSeconds
      ?? settings[SettingKeys.jobDefaultInteractionTimeout]
  }
}

@MainActor
final class RunningConversation {
  let address: StepAddress
  let id: UUID
  let policies: ConversationPolicies
  let timeLimitSeconds: Int?

  fileprivate var request: JobConversations.Request?
  fileprivate var openTask: Task<Void, Never>?
  fileprivate var isAssigned = false
  fileprivate(set) var hub: HarnessHub?
  fileprivate var observer: UUID?
  fileprivate var entriesBeforePrompt = 0
  fileprivate var fatalError: String?
  fileprivate var isReviewScheduled = false

  fileprivate(set) var wait: ConversationWait?
  var consideredWait: ConversationWait?
  fileprivate var timeLeft: TimeInterval?
  fileprivate var countingSince: TimerClock.Instant?
  fileprivate var cancelDeadline: (() -> Void)?

  fileprivate(set) var end: StepAttemptEnd?

  init(
    _ address: StepAddress, id: UUID, _ request: JobConversations.Request,
    policies: ConversationPolicies, timeLimitSeconds: Int?
  ) {
    self.address = address
    self.id = id
    self.request = request
    self.policies = policies
    self.timeLimitSeconds = timeLimitSeconds
    timeLeft = timeLimitSeconds.map(TimeInterval.init)
  }
}

extension JobRunner {
  func converse(
    _ address: StepAddress, _ step: HarnessStep, of run: JobRun, folder: String
  ) throws {
    let prompt: String
    do { prompt = try step.prompt.text(run.values) } catch {
      throw JobConversations.Unavailable(reason: "prompt: \(error.reason)")
    }
    guard !prompt.allSatisfy(\.isWhitespace) else {
      throw JobConversations.Unavailable(reason: "prompt: nothing is left after expanding {{...}}")
    }
    guard let workspaceFolder = workspaceFolder(run.workspace) else {
      throw JobConversations.Unavailable(reason: "the workspace no longer exists")
    }
    try JobCommand.requireFolder(folder)
    let artifacts = try store.artifacts(of: run.id)
    try JobCommand.createArtifacts(artifacts)
    let policies = ConversationPolicies(
      step: step.policies, job: run.definition.harness,
      settings: harness.settings(of: run.workspace))
    let request = JobConversations.Request(
      step: step, prompt: prompt, approval: policies.approval,
      workspace: run.workspace, workspaceFolder: workspaceFolder, folder: folder,
      artifacts: artifacts.path)
    let running = RunningConversation(
      address, id: try Self.conversation(of: step, in: run), request, policies: policies,
      timeLimitSeconds: run.definition.step(address.step).timeLimitSeconds)
    conversations.append(running)
    startNext(using: running.id)
  }

  private static func conversation(of step: HarnessStep, in run: JobRun) throws -> UUID {
    guard let source = step.continueFrom else { return UUID() }
    guard let conversation = run.steps[source]?.state.result?.conversation else {
      throw JobConversations.Unavailable(
        reason: "continueFrom: step \"\(source)\" has no conversation to continue")
    }
    return conversation
  }

  private func startNext(using conversation: UUID) {
    guard let first = conversations.first(where: { $0.id == conversation }),
      let request = first.request
    else { return }
    first.request = nil
    first.openTask = Task { await open(first, request) }
  }

  private func open(_ running: RunningConversation, _ request: JobConversations.Request) async {
    defer { running.openTask = nil }
    guard running.end == nil, !Task.isCancelled else { return }
    startDeadline(running)
    do {
      let opening = try await harness.prepare(request)
      guard running.end == nil else { return }
      do {
        try record(.init(attempts: [.assigned(running.address, conversation: running.id)]))
      } catch {
        throw JobConversations.Unavailable(reason: "could not record the conversation: \(error)")
      }
      running.isAssigned = true
      try await harness.takeFromTab(running.id)
      guard running.end == nil else { return }
      conversationsToRelease.insert(running.id)
      let hub = try await harness.open(
        opening, as: running.id,
        recorder: try recorder(
          running,
          environment: JobCommand.conversationEnvironment(artifacts: request.artifacts)))
      guard running.end == nil else { return }
      running.entriesBeforePrompt = hub.rootSession.transcript.committed.count
      running.hub = hub
      running.observer = hub.addObserver { [weak self, weak running] event in
        guard let running else { return }
        self?.conversationChanged(running, event)
      }
      hub.send(opening.message)
    } catch {
      let reason = HarnessTextSanitizer.sanitizeErrorMessage(
        Self.reason(error), fallback: "could not start the conversation")
      settle(running, succeeded: false, reason)
    }
  }

  private func recorder(
    _ running: RunningConversation, environment: [String: String]
  ) throws -> HarnessProcessRecorder {
    HarnessProcessRecorder(
      environment: environment, record: try store.groupRecords(of: running.address.run)
    ) { [weak self, weak running] group in
      guard let self, phase == .ready, let running, running.end == nil else {
        throw JobConversations.Unavailable(reason: "stopped")
      }
      do {
        try record(.init(attempts: [.launched(running.address, group: group)]))
      } catch {
        throw JobConversations.Unavailable(reason: "could not record the process: \(error)")
      }
    }
  }
}

extension JobRunner {
  private func conversationChanged(_ running: RunningConversation, _ event: HarnessHubEvent) {
    switch event {
    case .fatal(let message): running.fatalError = message
    case .historyTruncated(let sessionId, let count):
      guard sessionId == running.hub?.rootSession.id else { return }
      running.entriesBeforePrompt = min(running.entriesBeforePrompt, count)
    case .sessionsChanged, .inquiriesChanged, .entriesAppended: break
    case .pendingChanged, .liveProgressChanged, .contextUsageChanged, .unreadCompletionChanged,
      .titleChanged, .recoveredInput:
      return
    }
    guard !running.isReviewScheduled else { return }
    running.isReviewScheduled = true
    Self.onMain { [weak self] in
      running.isReviewScheduled = false
      self?.review(running)
    }
  }

  private func review(_ running: RunningConversation) {
    guard running.end == nil, let hub = running.hub else { return }
    if let error = running.fatalError {
      return settle(running, succeeded: false, error)
    }
    switch JobConversationProgress(of: hub, since: running.entriesBeforePrompt) {
    case .working: setWaitingInput(false, running)
    case .waitingAnswer where running.policies.interaction == .fail:
      settle(
        running, succeeded: false,
        "the agent needs an answer, and interactionPolicy is fail")
    case .waitingAnswer, .interrupted:
      if running.wait == nil { setWaitingInput(true, running) } else { onWaitUpdated?() }
    case .succeeded: settle(running, succeeded: true)
    case .failed(let reason): settle(running, succeeded: false, reason)
    }
  }

  private func setWaitingInput(_ isWaitingInput: Bool, _ running: RunningConversation) {
    guard (running.wait != nil) != isWaitingInput else { return }
    if isWaitingInput {
      guard let run = runs[running.address.run] else { return }
      if let since = running.countingSince { running.timeLeft? -= clock.now() - since }
      running.wait = ConversationWait(
        running.id, in: runs.callers(of: run).last ?? run, since: now())
    } else if let wait = running.wait {
      running.wait = nil
      onWaitEnded?(wait)
    }
    if running.end == nil { startDeadline(running) }
    let address = running.address
    advance { runs in
      runs.update(address.run) { $0.setWaitingInput(isWaitingInput, address.step) }
    }
  }

  private func startDeadline(_ running: RunningConversation) {
    running.cancelDeadline?()
    let now = clock.now()
    running.countingSince = now
    let limit: TimeInterval?
    let reason: String
    if running.wait != nil {
      let seconds = running.policies.interactionTimeoutSeconds
      limit = TimeInterval(seconds)
      reason = "no answer for \(seconds) s"
    } else {
      limit = running.timeLeft
      reason = "timed out after \(running.timeLimitSeconds ?? 0) s"
    }
    running.cancelDeadline = limit.map { limit in
      clock.schedule(now + limit, .main) { [weak self, weak running] in
        MainActor.assumeIsolated {
          guard let running else { return }
          self?.settle(running, succeeded: false, reason)
        }
      }
    }
  }
}

struct ConversationHeldByJob {
  let hub: HarnessHub
  let outermostRun: JobRun
}

extension JobRunner {
  var conversationsAwaitingAnswers: [ConversationHeldByJob] {
    conversations.compactMap { running in
      guard running.end == nil, running.policies.interaction != .fail, let hub = running.hub,
        let run = runs[running.address.run]
      else { return nil }
      return ConversationHeldByJob(hub: hub, outermostRun: runs.callers(of: run).last ?? run)
    }
  }

  func stopConversation(_ address: StepAddress) {
    guard let running = conversations.first(where: { $0.address == address }) else { return }
    settle(running, succeeded: false, "stopped")
  }

  private func settle(
    _ running: RunningConversation, succeeded: Bool, _ reason: String? = nil
  ) {
    guard running.end == nil else { return }
    let isUsingConversation = running.request == nil
    running.request = nil
    var end = StepAttemptEnd(succeeded: succeeded, reason: reason)
    if let hub = running.hub {
      let output = StepOutput(hub.rootSession.transcript.finalMessage())
      if succeeded || !output.text.isEmpty {
        end.output = output
        end.json = StepAttemptEnd.json(in: output)
      }
      running.observer.map(hub.removeObserver)
    }
    running.end = end
    let openTask = running.openTask
    running.openTask = nil
    openTask?.cancel()
    running.cancelDeadline?()
    setWaitingInput(false, running)
    Task {
      if isUsingConversation { await harness.stop(running.id) }
      await openTask?.value
      conversations.removeAll { $0 === running }
      finish(
        running.address, end, conversation: running.isAssigned ? running.id : nil, recordsEnd: true)
      startNext(using: running.id)
      notifyIfIdle()
    }
  }
}
