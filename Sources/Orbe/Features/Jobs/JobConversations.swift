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

  let runtime: HarnessRuntime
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
    var probeOverride: HarnessModelProbeResult?
    var invalidatedRetries = 0
    while true {
      try Task.checkCancellation()
      let settings = settings(of: workspace)
      let inspection = HarnessWorkspaceInspection.make(
        settings: settings, runtime: runtime,
        adapterStatuses: runtime.inspectAdapters(settings: settings), workspaceId: workspace,
        cwd: cwd)
      let probe = resolvedProbe(
        override: probeOverride, response: response, workspace: workspace, settings: settings,
        cwd: cwd)
      let resolution = resolveJobLaunch(
        try launchRequest(of: step, inspection), workspace: workspace, settings: settings, cwd: cwd,
        probe: probe)
      switch resolution {
      case .launch(let target):
        if try await waitForInstall(of: target.kind, inspection) { continue }
        return target
      case .needsModelProbe(let kind, let condition):
        if try await waitForInstall(of: kind, inspection) { continue }
        if let fallback = probeRetryOverride(probe: probe, retries: &invalidatedRetries) {
          probeOverride = fallback
          continue
        }
        let source = runtime.probeSource(for: kind, workspaceId: workspace, cwd: cwd)
        response = await runtime.probeModels(from: source, condition: condition)
        probeOverride = nil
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

  private func resolvedProbe(
    override: HarnessModelProbeResult?, response: HarnessModelProbeResponse?,
    workspace: UUID, settings: EffectiveSettings, cwd: String
  ) -> HarnessModelProbeResult? {
    if let override { return override }
    return response.map {
      $0.launchResult(
        for: runtime.probeSource(
          for: $0.source.kind, workspaceId: workspace, settings: settings, cwd: cwd))
    }
  }

  private func resolveJobLaunch(
    _ request: HarnessJobLaunchRequest, workspace: UUID, settings: EffectiveSettings,
    cwd: String, probe: HarnessModelProbeResult?
  ) -> HarnessJobLaunchResolution {
    HarnessFallbackResolver.resolveJobLaunch(
      request,
      modelOptions: { kind in
        HarnessModelCatalog.resolveOptions(
          for: kind, hubRegistry: runtime.hubRegistry,
          source: runtime.probeSource(
            for: kind, workspaceId: workspace, settings: settings, cwd: cwd))
      },
      effortCandidates: { kind, model in
        let source = runtime.probeSource(
          for: kind, workspaceId: workspace, settings: settings, cwd: cwd)
        return runtime.effortCatalog.fetchedCandidates(for: source)[model]
      },
      probe: probe)
  }

  private func probeRetryOverride(
    probe: HarnessModelProbeResult?, retries: inout Int
  ) -> HarnessModelProbeResult? {
    if probe == .invalidated {
      retries += 1
      if retries > HarnessFallbackResolver.maxInvalidatedModelProbeRetries {
        return .failed(HarnessMessages.modelProbeCancelled)
      }
      return nil
    }
    guard let probe else { return nil }
    return .failed(probe.failureReason ?? HarnessMessages.modelProbeCancelled)
  }

  private func waitForInstall(
    of kind: HarnessAgentKind, _ inspection: HarnessWorkspaceInspection
  ) async throws -> Bool {
    try Task.checkCancellation()
    guard inspection.environment.adapterStatuses[kind]?.resolution == .installing,
      let install = runtime.adapterCoordinator.installTask(for: kind)
    else { return false }
    _ = try await HarnessTaskWait.value(of: install)
    try Task.checkCancellation()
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
      switch evaluation.unavailability {
      case .quotaReached: true
      case .manualRetryRequired, .adapterUnavailable, .reserved, nil: false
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
