import Foundation

struct HarnessModelTargetState: Equatable, Sendable {
  let currentKind: HarnessAgentKind?
  let currentModel: String?
  var nextTurnSelection: HarnessModelTargetSelection?
  let modelSwitchBlocker: HarnessModelSwitchBlocker?
  let cliSelectionBlocker: HarnessParentHandoffBlocker?

  var selectedKind: HarnessAgentKind? { nextTurnSelection?.kind ?? currentKind }
  var selectedModel: String? {
    nextTurnSelection.map(\.modelId) ?? currentModel
  }
}

enum HarnessModelTargetResult: Equatable, Sendable {
  case switched(kind: HarnessAgentKind, model: String?)
  case appliesNextTurn
  case kept
  case rejected(String)
}

@MainActor
enum HarnessTargetApply<Input, Output> {
  case sync((Input) -> Output)
  case async((Input) async -> Output)
}

@MainActor
struct HarnessModelPaletteTarget {
  let readState: () -> HarnessModelTargetState?
  let initialCatalog: HarnessModelCatalogSnapshot
  let refreshCatalog: () -> HarnessModelCatalogSnapshot
  let applySelection: HarnessTargetApply<HarnessModelTargetSelection, HarnessModelTargetResult>
  let openAdapterSettings: (HarnessAgentKind) -> Void
  let usageStore: HarnessUsageStore?
  let modelProbeStore: HarnessModelProbeStore?
  let previewNow: Date?
  let isDraft: Bool
  var confirmCurrent: HarnessTargetApply<Void, HarnessModelTargetResult> = .sync { .kept }
  var efforts: HarnessDefaultEffortSource?
  var policy = HarnessFallbackPolicyReader()
  var connectedAgy: () -> HarnessAdapterCommand? = { nil }

  var launchQuotas: [HarnessAgentKind: HarnessCLIQuota] {
    HarnessUsageSelection(efforts: efforts, connected: connectedAgy()).quotas(in: usageStore)
  }

  var probeStatuses: [HarnessAgentKind: HarnessModelProbeStatus] {
    modelProbeStore?.statuses { efforts?.target(for: $0) } ?? [:]
  }
}

struct HarnessApprovalPolicyTargetState: Equatable, Sendable {
  let kind: HarnessAgentKind?
  let currentPolicy: HarnessApprovalPolicy
  let blocker: HarnessApprovalPolicySwitchBlocker?
  let hasRunningNextTurnApprovalSession: Bool
}

@MainActor
struct HarnessApprovalPolicyPaletteTarget {
  let readState: () -> HarnessApprovalPolicyTargetState?
  let applyPolicy: HarnessTargetApply<HarnessApprovalPolicy, HarnessSetApprovalPolicyResult>
}

struct HarnessEffortTargetState: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String
  let current: String?
  var options: [HarnessEffortOption]?
  var recommended: String?
  var draftSource: HarnessProbeSource?
  var blocker: HarnessEffortChangeBlocker?
  var openingEffort: String?
  var isConnectedAgy = false
}

extension HarnessEffortTargetState {
  @MainActor
  init(
    kind: HarnessAgentKind, model: String, effort: HarnessEffortDisplay,
    from source: HarnessDefaultEffortSource, blocker: HarnessEffortChangeBlocker? = nil
  ) {
    let candidates = source.candidates(for: kind, model: model)
    let current: String? = if case .value(let value) = effort { value } else { nil }
    let connected = source.connectedContext(kind)
    self.init(
      kind: kind, model: model, current: current,
      options: candidates?.options, recommended: candidates?.recommended,
      draftSource: source.target(for: kind),
      blocker: blocker,
      openingEffort: connected?.openingEffort,
      isConnectedAgy: connected != nil && kind == .agy)
  }
}

@MainActor
struct HarnessEffortPaletteTarget {
  let readState: () -> HarnessEffortTargetState?
  let applyEffort: HarnessTargetApply<String, HarnessSetEffortResult>
  let efforts: HarnessDefaultEffortSource
}

@MainActor
struct HarnessUsageSelection {
  var efforts: HarnessDefaultEffortSource?
  var connected: HarnessAdapterCommand?

  private func resolvedAgy(
    in store: HarnessUsageStore
  ) -> (command: String?, adapter: HarnessAdapterCommand?) {
    let command: String? =
      if let connected {
        connected.customAdapterCommand
      } else if let source = efforts?.probeSource(.agy) {
        source.customAdapterCommand
      } else {
        store.customAdapterCommandProvider(.agy)
      }
    let adapter =
      connected
      ?? store.agyAdapterCommandProvider(command).map { adapter in
        efforts.map { adapter.inDirectory($0.folder()) } ?? adapter
      }
    return (command, adapter)
  }

  func agyTarget(in store: HarnessUsageStore) -> HarnessUsageStore.AgyTarget {
    let resolved = resolvedAgy(in: store)
    return HarnessUsageStore.AgyTarget(command: resolved.command, adapter: resolved.adapter)
  }

  func quotas(in store: HarnessUsageStore?) -> [HarnessAgentKind: HarnessCLIQuota] {
    guard let store else { return [:] }
    guard connected != nil || efforts != nil else { return store.quotasByKind }
    let resolved = resolvedAgy(in: store)
    var quotas = store.quotasByKind
    quotas[.agy] = store.displayedAgyQuota(command: resolved.command, adapter: resolved.adapter)
    return quotas
  }

  func isRefreshing(in store: HarnessUsageStore?) -> Bool {
    guard let store else { return false }
    return store.isRefreshing(agyTarget: agyTarget(in: store))
  }

  func canRefreshManually(in store: HarnessUsageStore?) -> Bool {
    guard let store else { return false }
    return store.canRefreshManually(agyTarget: agyTarget(in: store))
  }

  func refresh(
    in store: HarnessUsageStore?,
    kinds: [HarnessAgentKind] = HarnessAgentKind.allCases,
    manual: Bool
  ) {
    let source = efforts?.probeSource(.agy)
    store?.refresh(
      kinds: kinds, force: manual, isManual: manual,
      customAdapterCommands: source.map { [.agy: $0.customAdapterCommand] } ?? [:],
      workspaceId: source?.workspaceId, cwd: efforts?.folder(), connectedAgy: connected)
  }
}

struct HarnessUsageTargetState: Equatable, Sendable {
  let activeKind: HarnessAgentKind?
  let activeModel: String?
  let contextUsage: HarnessContextUsage?
  let location: HarnessWorkingLocation?
  var modelHints: HarnessQuotaModelHints?
}

@MainActor
struct HarnessUsageTarget {
  let readState: () -> HarnessUsageTargetState
  let usageStore: HarnessUsageStore?
  let previewNow: Date?
  var policy = HarnessFallbackPolicyReader()
  var selection: () -> HarnessUsageSelection = { HarnessUsageSelection() }

  var quotas: [HarnessAgentKind: HarnessCLIQuota] { selection().quotas(in: usageStore) }

  var isRefreshing: Bool { selection().isRefreshing(in: usageStore) }

  var canRefreshManually: Bool { selection().canRefreshManually(in: usageStore) }

  func refresh(manual: Bool) { selection().refresh(in: usageStore, manual: manual) }
}

extension HarnessStreamModel {
  var displayedSession: HarnessSession? {
    liveHub?.sessionById[activeDisplayedSessionId]
  }
}

extension HarnessUsageTarget {
  static func fromStream(_ stream: HarnessStreamModel) -> HarnessUsageTarget {
    HarnessUsageTarget(
      readState: { [weak stream] in
        guard let stream else {
          return HarnessUsageTargetState(
            activeKind: nil, activeModel: nil, contextUsage: nil, location: nil)
        }
        if let draft = stream.draftPresentation {
          return HarnessUsageTargetState(
            activeKind: draft.activeKind, activeModel: draft.activeModel, contextUsage: nil,
            location: stream.workingLocation)
        }
        let summary =
          stream.inspectedSessionId.flatMap { id in stream.sessions.first { $0.id == id } }
          ?? stream.rootSummary
        let modelHints: HarnessQuotaModelHints? =
          if summary?.kind == .claude, let hub = stream.liveHub,
            let session = stream.displayedSession
          {
            HarnessQuotaModelHints.connectedClaude(for: session, in: hub)
          } else {
            nil
          }
        return HarnessUsageTargetState(
          activeKind: summary?.kind,
          activeModel: summary?.model,
          contextUsage: stream.isLive ? stream.displayedContextUsage : nil,
          location: stream.workingLocation,
          modelHints: modelHints
        )
      },
      usageStore: stream.usageStore,
      previewNow: stream.previewNow,
      policy: stream.fallbackPolicy,
      selection: { [weak stream] in
        let session = stream?.displayedSession
        return HarnessUsageSelection(
          efforts: stream?.efforts,
          connected: session?.kind == .agy ? session?.connection?.adapterCommand : nil)
      }
    )
  }
}
