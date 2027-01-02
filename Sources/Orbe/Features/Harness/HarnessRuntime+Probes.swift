import Foundation

struct HarnessProbeSource: Equatable, Sendable {
  let kind: HarnessAgentKind
  var workspaceId: UUID?
  let customAdapterCommand: String?
  var agyModels: AgySubcommandResolution?
  var globalGeneration: UInt64 = 0
  var workspaceGeneration: UInt64 = 0
  var installationGeneration: UInt64 = 0

  func inDirectory(_ cwd: String?) -> Self {
    guard let cwd, case .unsupportedCustomCommand(let command) = agyModels else { return self }
    var scoped = self
    scoped.agyModels = .unsupportedCustomCommand(command.inDirectory(cwd))
    return scoped
  }

  var cwd: String? {
    guard case .unsupportedCustomCommand(let command) = agyModels else { return nil }
    return command.agyLaunch?.cwd
  }

  func hasSameTarget(as other: HarnessProbeSource) -> Bool {
    guard kind == other.kind, customAdapterCommand == other.customAdapterCommand else {
      return false
    }
    if kind != .agy, customAdapterCommand == nil {
      return installationGeneration == other.installationGeneration
    }
    guard case .command(let command) = agyModels, case .command(let otherCommand) = other.agyModels
    else { return agyModels == other.agyModels }
    return command.hasSameTarget(as: otherCommand)
  }

  func hasSameConfiguration(as other: HarnessProbeSource) -> Bool {
    kind == other.kind && workspaceId == other.workspaceId
      && customAdapterCommand == other.customAdapterCommand
      && globalGeneration == other.globalGeneration
      && workspaceGeneration == other.workspaceGeneration
  }

  func hasSameTargetAndConfiguration(as other: HarnessProbeSource) -> Bool {
    hasSameConfiguration(as: other) && hasSameTarget(as: other)
  }
}

extension HarnessACPConnection {
  var probeSource: HarnessProbeSource {
    HarnessProbeSource(
      kind: kind, customAdapterCommand: adapterCommand.customAdapterCommand,
      agyModels: kind == .agy ? adapterCommand.agyModels : nil,
      installationGeneration: kind != .agy && adapterCommand.customAdapterCommand == nil
        ? installationGeneration : 0)
  }
}

struct HarnessModelProbeResponse: Sendable {
  let source: HarnessProbeSource
  let result: HarnessModelProbeResult

  static func joined(
    by source: HarnessProbeSource, task: Task<Self, Never>
  ) async -> Self {
    guard let response = try? await HarnessTaskWait.value(of: task) else {
      return Self(
        source: source, result: .failed(HarnessMessages.modelProbeCancelled))
    }
    var answered = source
    answered.agyModels = response.source.agyModels
    return Self(source: answered, result: response.result)
  }

  func launchResult(for current: HarnessProbeSource?) -> HarnessModelProbeResult {
    let value = validated(for: current)
    guard value == .invalidated, current?.hasSameTarget(as: source) == true else { return value }
    return .failed(HarnessMessages.modelProbeCancelled)
  }

  func validated(for current: HarnessProbeSource?) -> HarnessModelProbeResult {
    current?.hasSameTargetAndConfiguration(as: source) == true ? result : .invalidated
  }
}

extension HarnessRuntime {
  func probeModels(
    from source: HarnessProbeSource, condition: HarnessModelProbeCondition
  ) async -> HarnessModelProbeResponse {
    guard let id = source.workspaceId,
      probeSource(for: source.kind, workspaceId: id, cwd: source.cwd)
        .hasSameTargetAndConfiguration(as: source)
    else {
      return HarnessModelProbeResponse(source: source, result: .invalidated)
    }
    return await modelProbeStore.fetchModels(from: source, condition: condition)
  }

  func probeSource(
    for kind: HarnessAgentKind, workspaceId: UUID, settings: EffectiveSettings? = nil,
    cwd: String? = nil
  ) -> HarnessProbeSource {
    let settings = settings ?? effectiveSettingsForWorkspace(workspaceId)
    return probeSource(
      for: kind, workspaceId: workspaceId,
      customAdapterCommand: settings[SettingKeys.harnessAdapterCommand(for: kind)], cwd: cwd)
  }

  func probeSource(
    for kind: HarnessAgentKind, workspaceId: UUID?, customAdapterCommand: String?,
    cwd: String? = nil
  ) -> HarnessProbeSource {
    HarnessProbeSource(
      kind: kind, workspaceId: workspaceId, customAdapterCommand: customAdapterCommand,
      agyModels: kind == .agy
        ? adapterResolver.resolveAgyModels(
          customCommand: customAdapterCommand, path: adapterResolver.pathProvider()) : nil,
      globalGeneration: adapterConfiguration.globalGeneration(for: kind),
      workspaceGeneration: adapterConfiguration.workspaceGeneration(
        for: kind, workspaceId: workspaceId),
      installationGeneration: kind != .agy && customAdapterCommand == nil
        ? adapterConfiguration.installationGeneration(for: kind) : 0
    ).inDirectory(cwd)
  }

  func listModels(
    _ input: HarnessListModelsInput,
    workspaceId: UUID,
    currentHub: HarnessHub?
  ) async throws -> String {
    let settings = effectiveSettingsForWorkspace(workspaceId)
    let targets = input.cli.map { [$0] } ?? HarnessAgentKind.allCases
    let statuses = inspectAdapters(settings: settings)
    let sources = targets.filter { statuses[$0]?.isAvailable == true }.map {
      probeSource(for: $0, workspaceId: workspaceId, settings: settings, cwd: currentHub?.cwd)
    }
    let commands = Dictionary(
      uniqueKeysWithValues: sources.map { ($0.kind, $0.customAdapterCommand) })
    let usage = usageStore.refresh(
      kinds: sources.map(\.kind), force: input.refresh, customAdapterCommands: commands,
      workspaceId: workspaceId, cwd: currentHub?.cwd)
    var responses: [HarnessAgentKind: HarnessModelProbeResponse] = [:]
    await withTaskGroup(of: HarnessModelProbeResponse.self) { group in
      for source in sources {
        group.addTask { @MainActor in
          await self.probeModels(
            from: source, condition: input.refresh ? .always : .modelsOrEffortsMissing)
        }
      }
      for await response in group { responses[response.source.kind] = response }
    }
    try await HarnessTaskWait.value(of: usage)
    try Task.checkCancellation()
    let current = effectiveSettingsForWorkspace(workspaceId)
    let currentSources = Dictionary(
      uniqueKeysWithValues: HarnessAgentKind.allCases.map {
        (
          $0,
          probeSource(for: $0, workspaceId: workspaceId, settings: current, cwd: currentHub?.cwd)
        )
      })
    let results = responses.mapValues { $0.validated(for: currentSources[$0.source.kind]) }
    let catalog = HarnessModelCatalog.snapshot(
      settings: current, adapterResolver: adapterResolver,
      installingKinds: adapterCoordinator.installingKinds,
      resolveOptions: { kind in
        HarnessModelCatalog.resolveOptions(
          for: kind, hubRegistry: hubRegistry, currentHub: currentHub,
          source: currentSources[kind], probe: results[kind])
      }, currentRootKind: currentHub?.rootSession.kind)
    let hints = catalog.entry(for: .claude).resolvedOptions.quotaHints
    let policy = fallbackPolicyContext(
      settings: current, adapterStatuses: catalog.adapterStatuses, cwd: currentHub?.cwd,
      modelHints: hints)
    let efforts = currentSources.mapValues { source in
      switch results[source.kind] {
      case .fetched(_, _, let known), .alreadyAvailable(_, let known):
        return effortCatalog.listedEfforts(for: source, fallback: known)
      case .invalidated, .failed, nil: return effortCatalog.listedEfforts(for: source)
      }
    }
    let report = HarnessListModelsReport(
      targets: targets, catalog: catalog, efforts: efforts,
      fetchErrors: results.compactMapValues(\.failureReason), policy: policy)
    return try report.encodedJSON()
  }
}
