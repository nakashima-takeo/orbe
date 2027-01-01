import Foundation
import OrbeJobCore
import OrbeSessionLog

@MainActor
final class JobConversations {
  struct Unavailable: LocalizedError, Equatable {
    let reason: String
    var errorDescription: String? { reason }
  }

  struct Request {
    let step: HarnessStep
    let prompt: String
    let approval: HarnessApprovalPolicy
    let workspace: UUID
    let workspaceFolder: String
    let folder: String
    let artifacts: String
  }

  struct Opening {
    let message: HarnessDelivery
    fileprivate let request: Request
    fileprivate let start: (target: HarnessJobLaunchTarget, agent: HarnessAgentDefinition?)?
    fileprivate let context: HarnessContextProvider
  }

  private let runtime: HarnessRuntime
  var onHubChange: ((_ conversation: UUID) -> Void)?

  init(_ runtime: HarnessRuntime) { self.runtime = runtime }

  func settings(of workspace: UUID) -> EffectiveSettings {
    runtime.effectiveSettingsForWorkspace(workspace)
  }

  func prepare(_ request: Request) async throws -> Opening {
    let context = runtime.hubRegistry.makeContextProvider(
      tabCwd: request.folder, workspaceRootPath: request.workspaceFolder,
      workspaceId: request.workspace)
    if case .repositoryUntrusted(let target)? = HarnessSession.launchBlocker(
      in: request.folder, isTrusted: context.isTrusted)
    {
      throw HarnessHubError.repositoryUntrusted(target)
    }
    let (agent, skill) = try Self.agentAndSkill(of: request.step, in: context)
    let message = Self.message(request.prompt, skill)
    guard request.step.continueFrom == nil else {
      return Opening(message: message, request: request, start: nil, context: context)
    }
    let target = try await launchTarget(
      of: request.step, in: request.workspace, cwd: request.folder)
    return Opening(message: message, request: request, start: (target, agent), context: context)
  }

  static func untrusted(_ target: HarnessRepositoryTarget) -> String {
    "the folder to run in is not trusted: \(target.worktreeRoot) "
      + "(to trust it, start a harness conversation there and confirm, "
      + "or use Settings > Harness > Repository Trust)"
  }

  func takeFromTab(_ id: UUID) async throws(Unavailable) {
    guard runtime.hubRegistry.activeHub(for: id.uuidString)?.hasActiveOrWaitingWork != true else {
      throw Unavailable(reason: "continueFrom: the conversation is in use in a tab")
    }
    await close(id)
  }

  func open(
    _ opening: Opening, as id: UUID, recorder: HarnessProcessRecorder
  ) async throws -> HarnessHub {
    let hub: HarnessHub
    do {
      hub =
        if let (target, agent) = opening.start {
          try await openNew(id, opening, target, agent, recorder: recorder)
        } else {
          try await resume(id, opening, recorder: recorder)
        }
    } catch let error as HarnessAdapterError {
      throw Unavailable(reason: reason(error))
    } catch HarnessACPError.effortUnavailable(let unavailable) {
      throw Unavailable(reason: Self.reason(unavailable))
    }
    onHubChange?(id)
    return hub
  }

  private func openNew(
    _ id: UUID, _ opening: Opening, _ target: HarnessJobLaunchTarget,
    _ agent: HarnessAgentDefinition?, recorder: HarnessProcessRecorder
  ) async throws -> HarnessHub {
    let request = opening.request
    return try await runtime.hubRegistry.openNew(
      HarnessHubOptions(
        conversationId: id.uuidString, cwd: request.folder, workspaceId: request.workspace,
        workspaceRootPath: request.workspaceFolder, kind: target.kind,
        model: target.model, initialModelMode: target.initialModelMode, effort: target.effort,
        origin: .job, agent: agent,
        autoFallbackDisabled: target.autoFallbackDisabled,
        approvalPolicy: request.approval, adapterLauncher: launcher(for: request.workspace),
        contextProvider: opening.context, owner: .job, processRecorder: recorder))
  }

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

  func stop(_ id: UUID) async {
    let registry = runtime.hubRegistry
    guard
      registry.isHeldByJob(conversationId: id.uuidString)
        || !registry.openConversationIds.contains(id.uuidString)
    else { return }
    await close(id)
    await runtime.hookRunner.waitForHooks(ofConversation: id.uuidString)
  }

  private func close(_ id: UUID) async {
    let registry = runtime.hubRegistry
    registry.activeHub(for: id.uuidString)?.emitSessionEndIfNeeded(reason: .closed)
    let stopping = registry.beginShutdown(conversationId: id.uuidString)
    onHubChange?(id)
    await stopping?.value
  }

  func savedConversations() throws -> [HarnessConversationStore.JobConversation] {
    try runtime.conversationStore.jobConversations()
  }

  func isJobConversation(_ id: UUID) -> Bool { runtime.conversationStore.isJobConversation(id) }

  func status(of id: UUID) -> HarnessStatusProjection? {
    runtime.hubRegistry.jobHub(for: id.uuidString).flatMap(HarnessStatusProjection.derive)
  }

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

  private static func agentAndSkill(
    of step: HarnessStep, in context: HarnessContextProvider
  ) throws(Unavailable) -> (HarnessAgentDefinition?, HarnessSkillDefinition?) {
    if let agent = step.agent {
      switch context.resolveAgentForStart(name: agent, skillName: step.skill) {
      case .available(let agent, let skill): return (agent, skill)
      case .agentUnavailable(let reason): throw Unavailable(reason: "agent: \(reason)")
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

extension JobConversations {
  private func launchTarget(
    of step: HarnessStep, in workspace: UUID, cwd: String
  ) async throws -> HarnessJobLaunchTarget {
    var response: HarnessModelProbeResponse?
    while true {
      let settings = settings(of: workspace)
      let inspection = HarnessWorkspaceInspection.make(
        settings: settings, runtime: runtime,
        adapterStatuses: runtime.inspectAdapters(settings: settings), workspaceId: workspace,
        cwd: cwd)
      let probe = response.map {
        $0.launchResult(
          for: runtime.probeSource(for: $0.source.kind, workspaceId: workspace, settings: settings))
      }
      let resolution = HarnessFallbackResolver.resolveJobLaunch(
        try launchRequest(of: step, inspection),
        modelOptions: { kind in
          HarnessModelCatalog.resolveOptions(
            for: kind, hubRegistry: runtime.hubRegistry,
            source: runtime.probeSource(for: kind, workspaceId: workspace, settings: settings)
              .inDirectory(cwd))
        },
        effortCandidates: { kind, model in
          let source = runtime.probeSource(for: kind, workspaceId: workspace, settings: settings)
          return runtime.effortCatalog.fetchedCandidates(for: source)[model]
        },
        probe: probe)
      switch resolution {
      case .launch(let target):
        if await waitForInstall(of: target.kind, inspection) { continue }
        return target
      case .needsModelProbe(let kind, let condition):
        if await waitForInstall(of: kind, inspection) { continue }
        let source = runtime.probeSource(for: kind, workspaceId: workspace)
        response = await runtime.probeModels(from: source, condition: condition)
      case .allFallbackCandidatesUnavailable(let resolution):
        return try candidateToRecover(in: resolution)
      case .explicitModelInvalid(let kind, let requested, let models):
        let known = models.isEmpty ? "" : "; its models are \(models.joined(separator: ", "))"
        throw Unavailable(reason: "\"\(requested)\" is not a model of \(kind.rawValue)\(known)")
      case .explicitModelOptionsUnavailable(let kind, let requested):
        let detail = probe?.failureReason.map { ": \($0)" } ?? ""
        throw Unavailable(
          reason: "could not read the models of \(kind.rawValue) to check \"\(requested)\"\(detail)"
        )
      case .explicitEffortUnavailable(let unavailable):
        throw Unavailable(reason: Self.reason(unavailable))
      case .explicitTargetUnavailable(let evaluation):
        throw Unavailable(reason: reason([evaluation]))
      }
    }
  }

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
    of step: HarnessStep, _ inspection: HarnessWorkspaceInspection
  ) throws(Unavailable) -> HarnessJobLaunchRequest {
    let explicitKind = step.cli.map(HarnessAgentKind.init)
    let initial = inspection.makeInitialDraft()
    guard let fallbackKind = explicitKind ?? initial.kind else {
      let error = HarnessAdapterResolver.representativeError(
        from: inspection.environment.adapterStatuses)
      throw Unavailable(reason: "no agent CLI can be used: \(reason(error))")
    }
    return HarnessJobLaunchRequest(
      explicitKind: explicitKind, explicitModel: step.model, explicitEffort: step.effort,
      globalChain: inspection.rootChain,
      fallbackKind: fallbackKind, fallbackModel: initial.model,
      lastManualModel: explicitKind.flatMap { inspection.config.lastManualModel(for: $0) },
      policy: inspection.policy)
  }

  private func candidateToRecover(
    in resolution: HarnessChainResolution
  ) throws(Unavailable) -> HarnessJobLaunchTarget {
    let candidates = zip(resolution.chain, resolution.evaluations)
    let recovering = candidates.first { _, evaluation in
      if case .quotaReached = evaluation.unavailability {
        !evaluation.requiresManualRetry
      } else {
        false
      }
    }
    guard let (candidate, _) = recovering else {
      throw Unavailable(
        reason: "\(Self.noUsableCandidate)\n\(reason(resolution.evaluations))")
    }
    return HarnessJobLaunchTarget(
      kind: candidate.kind, model: candidate.model, initialModelMode: .required,
      autoFallbackDisabled: false)
  }

  private static let noUsableCandidate = "no candidate of the fallback priority can be used"

  static func reason(_ exhausted: HarnessFallbackExhaustedDetail, isPinned: Bool) -> String {
    let candidates = exhausted.candidates.map { candidate in
      let detail =
        switch candidate.reason {
        case .quotaExhausted(let pool, let reset):
          quota(pool, isUsedUp: true, until: reset.map(Date.init(millisSince1970:)))
        case .thresholdReached(let pool, _, let reset):
          quota(pool, isUsedUp: false, until: reset.map(Date.init(millisSince1970:)))
        case .manualRetryRequired: L10n.string(.harnessExhaustedReasonManualRetry, .ja)
        case .poolReserved: reserved
        case .adapterUnavailable: "its CLI is unavailable"
        case .switchFailed(let detail): HarnessTextSanitizer.sanitizeTitle(detail)
        }
      return unusable(candidate.kind, candidate.model, detail)
    }
    return ((isPinned ? [] : [noUsableCandidate]) + candidates).joined(separator: "\n")
  }

  private static func reason(_ unavailable: HarnessUnavailableEffort) -> String {
    let target = "\(unavailable.kind.rawValue)/\(unavailable.model)"
    let problem = "\"\(unavailable.effort)\" is not an effort of \(target)"
    return switch unavailable.selectable {
    case nil: "\(problem); remove effort to use the default of the model"
    case []?: "\(target) has no effort setting; remove effort"
    case let efforts?: "\(problem); its efforts are \(efforts.joined(separator: ", "))"
    }
  }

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
      case .quotaReached where evaluation.requiresManualRetry:
        L10n.string(.harnessExhaustedReasonManualRetry, .ja)
      case .quotaReached(_, let isHardLimit, let slot, let recoveryAt, _):
        Self.quota(
          slot.map(HarnessUsagePresentation.windowLabel), isUsedUp: isHardLimit, until: recoveryAt)
      case nil: nil
      }
    return Self.unusable(evaluation.kind, evaluation.model, detail)
  }

  private func reason(_ error: HarnessAdapterError) -> String {
    "\(adapterProblem(error)) \(Self.adapterSettings)"
  }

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
