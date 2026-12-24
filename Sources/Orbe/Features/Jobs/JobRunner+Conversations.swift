import Foundation
import OrbeJobCore

/// 会話に適用するポリシー。ステップ、ジョブ、設定（`job-default-*`）の順に、指定のあるものを使う。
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

/// 動かしている AI のステップ。終わりが決まった後も、会話が止まり切るまで残る。
///
/// 会話（`hub`）とタイマーを持つので、そのどちらに渡す閉包も、これを弱く持つ。
@MainActor
final class RunningConversation {
  let address: StepAddress
  let id: UUID
  let policies: ConversationPolicies
  let timeLimitSeconds: Int?

  /// 会話に求めるもの。使い始めたら nil。
  fileprivate var request: JobConversations.Request?
  /// 会話の ID を試行に保存した。
  fileprivate var isAssigned = false
  /// 指示文を送った会話。
  fileprivate(set) var hub: HarnessHub?
  fileprivate var observer: UUID?
  /// 指示文を送る前の、親の記録の数。
  fileprivate var entriesBeforePrompt = 0
  fileprivate var fatalError: String?
  fileprivate var isReviewScheduled = false

  /// 今の確認待ち。動作中か、終わりが決まった後なら nil。
  fileprivate(set) var wait: ConversationWait?
  /// 知らせるかどうかを決めた確認待ち。
  var consideredWait: ConversationWait?
  /// 時間の上限までの残り。確認待ちの間は減らない。
  fileprivate var timeLeft: TimeInterval?
  fileprivate var countingSince: TimerClock.Instant?
  fileprivate var cancelDeadline: (() -> Void)?

  /// 作業を進めている。ほかのステップが会話を使い終えること、利用者の答え、利用枠の回復のどれかだけを待つ間は false。
  var isWorking: Bool {
    guard request == nil, wait == nil else { return false }
    guard let sessions = hub?.sessionList, sessions.contains(where: { $0.recoveryWait != nil })
    else { return true }
    return sessions.contains { [.connecting, .working].contains($0.state(hasPermission: false)) }
  }

  /// 決まった結果。会話が止まり切ってから記録する。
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

// MARK: - 始まり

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

  /// 引き継ぎ元が使った会話か、新しい会話。
  private static func conversation(of step: HarnessStep, in run: JobRun) throws -> UUID {
    guard let source = step.continueFrom else { return UUID() }
    guard let conversation = run.steps[source]?.state.result?.conversation else {
      throw JobConversations.Unavailable(
        reason: "continueFrom: step \"\(source)\" has no conversation to continue")
    }
    return conversation
  }

  /// 1 つの会話を使うステップは、同時には 1 つ。ほかは、受け付けた順に待つ。
  private func startNext(using conversation: UUID) {
    guard let first = conversations.first(where: { $0.id == conversation }),
      let request = first.request
    else { return }
    first.request = nil
    Task { await open(first, request) }
  }

  private func open(_ running: RunningConversation, _ request: JobConversations.Request) async {
    do {
      let opening = try await harness.prepare(request)
      guard running.end == nil else { return }
      let assigned = StepAttemptEvent.assigned(running.address, conversation: running.id)
      do { try record(JobStateChanges(attempts: [assigned])) {} } catch {
        throw JobConversations.Unavailable(reason: "could not record the conversation: \(error)")
      }
      running.isAssigned = true
      startDeadline(running)
      try await harness.takeFromTab(running.id)
      guard running.end == nil else { return }
      let hub = try await harness.open(
        opening, as: running.id,
        recorder: try recorder(
          running,
          environment: JobCommand.conversationEnvironment(
            artifacts: request.artifacts, workspace: request.workspace)))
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

  /// どの時点で強制終了しても、記録の無い AI が動いていないように、保存できたプロセスだけを動かす。
  private func recorder(
    _ running: RunningConversation, environment: [String: String]
  ) throws -> HarnessProcessRecorder {
    HarnessProcessRecorder(
      environment: environment, record: try store.groupRecords(of: running.address.run)
    ) { [weak self, weak running] group in
      guard let self, phase == .ready, let running, running.end == nil else {
        throw JobConversations.Unavailable(reason: "stopped")
      }
      let launched = StepAttemptEvent.launched(running.address, group: group)
      do { try record(JobStateChanges(attempts: [launched])) {} } catch {
        throw JobConversations.Unavailable(reason: "could not record the process: \(error)")
      }
    }
  }
}

// MARK: - 途中の変化

extension JobRunner {
  private func conversationChanged(_ running: RunningConversation, _ event: HarnessHubEvent) {
    switch event {
    case .fatal(let message): running.fatalError = message
    case .sessionsChanged, .inquiriesChanged, .entriesAppended: break
    case .pendingChanged, .liveProgressChanged, .contextUsageChanged, .unreadCompletionChanged,
      .titleChanged, .recoveredInput:
      return
    }
    // 終わりの判断は取り消せない。更新の途中の、実際には無い状態を見ないように、一段落した後に 1 回だけ見る。
    guard !running.isReviewScheduled else { return }
    running.isReviewScheduled = true
    Self.onMain { [weak self] in
      running.isReviewScheduled = false
      self?.review(running)
      self?.syncActivity()
    }
  }

  private func review(_ running: RunningConversation) {
    guard running.end == nil, let hub = running.hub else { return }
    if let error = running.fatalError {
      return settle(running, succeeded: false, error)
    }
    switch JobConversationProgress(of: hub, since: running.entriesBeforePrompt) {
    case .working: setWaitingInput(false, running)
    case .waitingInput where running.policies.interaction == .fail:
      settle(
        running, succeeded: false,
        "the agent needs an answer, and interactionPolicy is fail")
    case .waitingInput: setWaitingInput(true, running)
    case .succeeded: settle(running, succeeded: true)
    case .failed(let reason): settle(running, succeeded: false, reason)
    }
  }

  private func setWaitingInput(_ isWaitingInput: Bool, _ running: RunningConversation) {
    guard (running.wait != nil) != isWaitingInput else { return }
    if isWaitingInput {
      if let since = running.countingSince { running.timeLeft? -= clock.now() - since }
      running.wait = ConversationWait(conversation: running.id, since: clock.now())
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

  /// 確認待ちの間は確認待ちの上限を、それ以外では時間の上限の残りを数える。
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

// MARK: - 終わり

extension JobRunner {
  func stopConversation(_ address: StepAddress) {
    guard let running = conversations.first(where: { $0.address == address }) else { return }
    settle(running, succeeded: false, "stopped")
  }

  /// 終わりを決め、会話が止まり切ってから記録する。最初に決めたものだけが残り、その後に届いた変化は無視する。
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
    running.cancelDeadline?()
    // 会話が止まり切るまでの間に、答えを待っている実行として見せない。
    setWaitingInput(false, running)
    Task {
      if isUsingConversation { await harness.stop(running.id) }
      conversations.removeAll { $0 === running }
      finish(
        running.address, end, conversation: running.isAssigned ? running.id : nil, recordsEnd: true)
      startNext(using: running.id)
      notifyIfIdle()
    }
  }
}
