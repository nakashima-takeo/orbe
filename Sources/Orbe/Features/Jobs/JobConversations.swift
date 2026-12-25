import Foundation
import OrbeJobCore
import OrbeSessionLog

/// ジョブのステップが会話を使うときの、ハーネスへの唯一の入口。
@MainActor
final class JobConversations {
  /// 会話を始められない理由。
  struct Unavailable: LocalizedError, Equatable {
    let reason: String
    var errorDescription: String? { reason }
  }

  /// 会話に求めるもの。
  struct Request {
    let step: HarnessStep
    /// `{{...}}` を展開した指示文。
    let prompt: String
    let approval: HarnessApprovalPolicy
    let workspace: UUID
    let workspaceFolder: String
    /// 会話を動かすフォルダ。
    let folder: String
    /// 実行の成果物フォルダ。
    let artifacts: String
  }

  /// 始め方の決まった会話。
  struct Opening {
    let message: HarnessDelivery
    fileprivate let request: Request
    /// nil なら、保存した会話を続ける。
    fileprivate let start: (target: HarnessAgentLaunchTarget, role: HarnessRoleDefinition?)?
    fileprivate let context: HarnessContextProvider
  }

  private let runtime: HarnessRuntime
  /// 会話を動かすハブを、開いたか、止め始めた。止め始めたときは、会話を保存した後に呼ぶ。
  var onHubChange: ((_ conversation: UUID) -> Void)?

  init(_ runtime: HarnessRuntime) { self.runtime = runtime }

  /// ワークスペースの実効設定。
  func settings(of workspace: UUID) -> EffectiveSettings {
    runtime.effectiveSettingsForWorkspace(workspace)
  }

  /// ロールとスキルを確かめ、起動先を決める。会話は作らない。アダプタの導入の終わりと、モデルの一覧の取得を待つことがある。
  func prepare(_ request: Request) async throws -> Opening {
    let context = runtime.hubRegistry.makeContextProvider(
      tabCwd: request.folder, workspaceRootPath: request.workspaceFolder,
      workspaceId: request.workspace)
    let (role, skill) = try Self.roleAndSkill(of: request.step, in: context)
    let message = Self.message(request.prompt, skill)
    guard request.step.continueFrom == nil else {
      return Opening(message: message, request: request, start: nil, context: context)
    }
    let target = try await launchTarget(of: request.step, role: role, in: request.workspace)
    return Opening(message: message, request: request, start: (target, role), context: context)
  }

  /// 続ける会話をタブがつないでいれば、切り離す。AI が動いていれば、利用者の作業を止めないように、誤りにする。
  func takeFromTab(_ id: UUID) async throws(Unavailable) {
    guard runtime.hubRegistry.activeHub(for: id.uuidString)?.hasActiveOrWaitingWork != true else {
      throw Unavailable(reason: "continueFrom: the conversation is in use in a tab")
    }
    await close(id)
  }

  /// 会話を開き、指示文を受け取れるようになるまで待つ。
  func open(
    _ opening: Opening, as id: UUID, recorder: HarnessProcessRecorder
  ) async throws -> HarnessHub {
    let hub: HarnessHub
    do {
      hub =
        if let (target, role) = opening.start {
          try await openNew(id, opening, target, role, recorder: recorder)
        } else {
          try await resume(id, opening, recorder: recorder)
        }
    } catch let error as HarnessAdapterError {
      throw Unavailable(reason: reason(error))
    }
    onHubChange?(id)
    return hub
  }

  private func openNew(
    _ id: UUID, _ opening: Opening, _ target: HarnessAgentLaunchTarget,
    _ role: HarnessRoleDefinition?, recorder: HarnessProcessRecorder
  ) async throws -> HarnessHub {
    let request = opening.request
    return try await runtime.hubRegistry.openNew(
      HarnessHubOptions(
        conversationId: id.uuidString, cwd: request.folder, workspaceId: request.workspace,
        workspaceRootPath: request.workspaceFolder, kind: target.kind,
        model: target.model, initialModelMode: target.initialModelMode, origin: .job, role: role,
        autoFallbackDisabled: target.autoFallbackDisabled,
        approvalPolicy: request.approval, adapterLauncher: launcher(for: request.workspace),
        contextProvider: opening.context, owner: .job, processRecorder: recorder))
  }

  /// 前のステップで指定した CLI とモデルからは、続けるときも移らない。
  private func resume(
    _ id: UUID, _ opening: Opening, recorder: HarnessProcessRecorder
  ) async throws -> HarnessHub {
    let request = opening.request
    do {
      return try await runtime.hubRegistry.openResumed(
        conversationId: id.uuidString,
        options: HarnessHubResumeOptions(
          approvalPolicy: request.approval, pinnedModelMode: .required,
          adapterLauncher: launcher(for: request.workspace), contextProvider: opening.context,
          contextWorkspaceId: request.workspace, contextWorkspaceRootPath: request.workspaceFolder,
          owner: .job, processRecorder: recorder))
    } catch let error as HarnessStoreError {
      throw Unavailable(reason: "continueFrom: \(error.localizedDescription)")
    }
  }

  /// 会話のプロセスと、会話が起動したフックが、すべて終わるまで待つ。タブが持つ会話には触れない。
  func stop(_ id: UUID) async {
    let registry = runtime.hubRegistry
    guard
      registry.isHeldByJob(conversationId: id.uuidString)
        || !registry.openConversationIds.contains(id.uuidString)
    else { return }
    await close(id)
    await runtime.hookRunner.waitForHooks(ofConversation: id.uuidString)
  }

  /// 会話のプロセスが、すべて終わるまで待つ。
  private func close(_ id: UUID) async {
    let registry = runtime.hubRegistry
    registry.activeHub(for: id.uuidString)?.emitSessionEndIfNeeded(reason: .closed)
    let stopping = registry.beginShutdown(conversationId: id.uuidString)
    onHubChange?(id)
    await stopping?.value
  }

  /// 会話 DB に残っている、ジョブの会話。
  func savedConversations() throws -> [HarnessConversationStore.JobConversation] {
    try runtime.conversationStore.jobConversations()
  }

  func isJobConversation(_ id: UUID) -> Bool { runtime.conversationStore.isJobConversation(id) }

  /// 動いている会話と、タブで開いている会話は残す。どの会話がタブにあるか分からなければ、1 件も消さない。
  func delete(_ conversations: [UUID]) throws {
    guard let inTabs = runtime.conversationsInTabs() else {
      throw Unavailable(reason: "the conversations in tabs are unknown")
    }
    let open = Set(runtime.hubRegistry.openConversationIds.compactMap(UUID.init(uuidString:)))
    let unused = conversations.filter { !inTabs.contains($0) && !open.contains($0) }
    if !unused.isEmpty { try runtime.conversationStore.deleteJobConversations(unused) }
  }

  private func launcher(for workspace: UUID) -> HarnessAdapterLauncher {
    runtime.makeAdapterLauncher { [self] in settings(of: workspace) }
  }

  private static func message(
    _ prompt: String, _ skill: HarnessSkillDefinition?
  ) -> HarnessDelivery {
    guard let skill else { return HarnessMessages.jobPrompt(prompt) }
    return HarnessMessages.humanSkill(
      shown: "/\(skill.name) \(prompt)", skill: skill, args: prompt)
  }

  private static func roleAndSkill(
    of step: HarnessStep, in context: HarnessContextProvider
  ) throws(Unavailable) -> (HarnessRoleDefinition?, HarnessSkillDefinition?) {
    if let role = step.role {
      switch context.resolveRoleForStart(name: role, skillName: step.skill) {
      case .available(let role, let skill): return (role, skill)
      case .roleUnavailable(let reason): throw Unavailable(reason: "role: \(reason)")
      case .skillUnavailable(let reason): throw Unavailable(reason: "skill: \(reason)")
      }
    }
    guard let skill = step.skill else { return (nil, nil) }
    switch context.resolveSkill(name: skill) {
    case .available(let skill): return (nil, skill)
    case .unavailable(let reason): throw Unavailable(reason: "skill: \(reason)")
    }
  }
}

// MARK: - 起動先

extension JobConversations {
  /// 子エージェントの起動と同じ決め方をする。`cli` を省き、優先順も空なら、新しいタブの初期値にする。選んだ CLI のアダプタが
  /// 導入中なら、導入の終わりを待って決め直す。
  private func launchTarget(
    of step: HarnessStep, role: HarnessRoleDefinition?, in workspace: UUID
  ) async throws -> HarnessAgentLaunchTarget {
    var probe: HarnessAgentModelProbeOutcome?
    while true {
      let settings = settings(of: workspace)
      let inspection = HarnessWorkspaceInspection.make(
        settings: settings, workspaceId: workspace, runtime: runtime,
        adapterStatuses: runtime.inspectAdapters(settings: settings))
      let resolution = HarnessFallbackResolver.resolveAgentLaunch(
        try launchRequest(of: step, role: role, inspection),
        modelOptions: { kind in
          runtime.modelCatalog(settings: settings).entry(for: kind).options.map(\.value)
        }, didProbeModelOptions: probe != nil)
      switch resolution {
      case .launch(let target):
        if await waitForInstall(of: target.kind, inspection) { continue }
        return target
      case .needsModelProbe(let kind):
        if await waitForInstall(of: kind, inspection) { continue }
        probe =
          await runtime.hubRegistry.agentModelOptionsProbe?(kind, workspace)
          ?? .failed("the models cannot be read")
      case .allFallbackCandidatesUnavailable(let resolution):
        return try candidateToRecover(in: resolution)
      case .explicitModelInvalid(let kind, let requested, let models):
        let known = models.isEmpty ? "" : "; its models are \(models.joined(separator: ", "))"
        throw Unavailable(reason: "\"\(requested)\" is not a model of \(kind.rawValue)\(known)")
      case .explicitModelOptionsUnavailable(let kind, let requested):
        let detail = if case .failed(let reason) = probe { ": \(reason)" } else { "" }
        throw Unavailable(
          reason: "could not read the models of \(kind.rawValue) to check \"\(requested)\"\(detail)"
        )
      case .explicitTargetUnavailable(let evaluation):
        throw Unavailable(reason: reason([evaluation]))
      }
    }
  }

  /// 待ったかどうかを返す。
  private func waitForInstall(
    of kind: HarnessAgentKind, _ inspection: HarnessWorkspaceInspection
  ) async -> Bool {
    guard inspection.environment.adapterStatuses[kind]?.resolution == .installing,
      let install = runtime.adapterCoordinator.installTask(for: kind)
    else { return false }
    await install.value
    return true
  }

  private func launchRequest(
    of step: HarnessStep, role: HarnessRoleDefinition?, _ inspection: HarnessWorkspaceInspection
  ) throws(Unavailable) -> HarnessAgentLaunchRequest {
    let explicitKind = step.cli.map(HarnessAgentKind.init)
    let initial = inspection.makeInitialDraft()
    guard let callerKind = explicitKind ?? initial.kind else {
      let error = HarnessAdapterResolver.representativeError(
        from: inspection.environment.adapterStatuses)
      throw Unavailable(reason: "no agent CLI can be used: \(reason(error))")
    }
    let priority = role.map {
      inspection.config.resolveRoleFallbackPriority(
        for: $0.name, workspaceId: inspection.workspaceId)
    }
    return HarnessAgentLaunchRequest(
      explicitKind: explicitKind, explicitModel: step.model,
      effectiveChain: priority?.effectiveChain ?? inspection.rootChain,
      roleSpecificChain: priority.map { $0.isRoleSpecific ? $0.effectiveChain : [] } ?? [],
      callerKind: callerKind, callerModel: initial.model,
      lastManualModel: explicitKind.flatMap { inspection.config.lastManualModel(for: $0) },
      policy: inspection.policy)
  }

  /// 上限に達しただけの候補なら、開いておけば、ハーネスが枠の回復を待って指示文を送る。
  private func candidateToRecover(
    in resolution: HarnessChainResolution
  ) throws(Unavailable) -> HarnessAgentLaunchTarget {
    let candidates = zip(resolution.chain, resolution.evaluations)
    let recovering = candidates.first { _, evaluation in
      if case .quotaReached = evaluation.unavailability { true } else { false }
    }
    guard let (candidate, _) = recovering else {
      throw Unavailable(
        reason: "\(Self.noUsableCandidate)\n\(reason(resolution.evaluations))")
    }
    return HarnessAgentLaunchTarget(
      kind: candidate.kind, model: candidate.model, initialModelMode: .required, assigned: true,
      autoFallbackDisabled: false)
  }

  private static let noUsableCandidate = "no candidate of the fallback priority can be used"

  /// 枠が尽きて止まった会話の、使えない起動先と理由。`isPinned` は、起動先を移らないと決めた会話か。
  static func reason(_ exhausted: HarnessFallbackExhaustedDetail, isPinned: Bool) -> String {
    let candidates = exhausted.candidates.map { candidate in
      let detail =
        switch candidate.reason {
        case .quotaExhausted(let pool, let reset):
          quota(pool, isUsedUp: true, until: reset.map(Date.init(millisSince1970:)))
        case .thresholdReached(let pool, _, let reset):
          quota(pool, isUsedUp: false, until: reset.map(Date.init(millisSince1970:)))
        case .poolReserved: reserved
        case .adapterUnavailable: "its CLI is unavailable"
        case .switchFailed(let detail): HarnessTextSanitizer.sanitizeTitle(detail)
        }
      return unusable(candidate.kind, candidate.model, detail)
    }
    return ((isPinned ? [] : [noUsableCandidate]) + candidates).joined(separator: "\n")
  }

  /// 使えない起動先と理由。アダプタを使えないものがあれば、直す場所も示す。
  private func reason(_ evaluations: [HarnessCandidateEvaluation]) -> String {
    let isAdapterUnavailable = evaluations.contains {
      if case .adapterUnavailable = $0.unavailability { true } else { false }
    }
    return (evaluations.map(reason) + (isAdapterUnavailable ? [Self.adapterSettings] : []))
      .joined(separator: "\n")
  }

  private func reason(_ evaluation: HarnessCandidateEvaluation) -> String {
    let detail: String? =
      switch evaluation.unavailability {
      case .adapterUnavailable(let error): adapterProblem(error)
      case .reserved: Self.reserved
      case .quotaReached(_, let isHardLimit, let slot, let recoveryAt, _):
        Self.quota(
          slot.map(HarnessUsagePresentation.windowLabel), isUsedUp: isHardLimit, until: recoveryAt)
      case nil: nil
      }
    return Self.unusable(evaluation.kind, evaluation.model, detail)
  }

  /// アダプタを使えない理由と、直す場所。
  private func reason(_ error: HarnessAdapterError) -> String {
    "\(adapterProblem(error)) \(Self.adapterSettings)"
  }

  /// 未導入なら、導入できなかった原因も示す。
  private func adapterProblem(_ error: HarnessAdapterError) -> String {
    let problem = error.localizedMessage(.en)
    guard error.isMissingAdapter else { return problem }
    let coordinator = runtime.adapterCoordinator
    let kinds = error.focusKind.map { [$0] } ?? HarnessAgentKind.allCases
    if let failure = kinds.compactMap({ coordinator.errorByKind[$0] }).first {
      return "\(problem) The installation failed: \(failure.localizedMessage(.en))"
    }
    if let failure = coordinator.registryError {
      return "\(problem) The Official Registry could not be read: \(failure.localizedMessage(.en))"
    }
    return problem
  }

  private static let adapterSettings = "Install or fix it in Settings > Harness > ACP Adapters."

  private static let reserved = "its quota is reserved"

  private static func quota(_ name: String?, isUsedUp: Bool, until recovery: Date?) -> String {
    [
      "the", name.map { HarnessTextSanitizer.sanitizeTitle($0) },
      isUsedUp ? "quota is used up" : "quota has reached the switch threshold",
      recovery.map { "until \(SessionEvent.iso8601($0))" },
    ].compactMap(\.self).joined(separator: " ")
  }

  private static func unusable(
    _ kind: HarnessAgentKind, _ model: String?, _ detail: String?
  ) -> String {
    let target = [kind.rawValue, model].compactMap(\.self).joined(separator: "/")
    return "\(target) cannot be used" + (detail.map { ": \($0)" } ?? "")
  }
}

extension HarnessAgentKind {
  fileprivate init(_ cli: HarnessStep.CLI) {
    self =
      switch cli {
      case .claude: .claude
      case .codex: .codex
      case .agy: .agy
      }
  }
}
