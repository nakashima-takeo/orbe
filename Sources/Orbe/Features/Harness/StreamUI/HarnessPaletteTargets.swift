import Foundation

struct HarnessModelTargetState: Equatable, Sendable {
  let currentKind: HarnessAgentKind?
  let currentModel: String?
  let modelSwitchBlocker: HarnessModelSwitchBlocker?
  let parentHandoffBlocker: HarnessParentHandoffBlocker?
}

struct HarnessModelTargetSelection: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: HarnessHandoffModelSelection
}

enum HarnessModelTargetResult: Equatable, Sendable {
  case switched(kind: HarnessAgentKind, model: String?)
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

  func quotas(in store: HarnessUsageStore?) -> [HarnessAgentKind: HarnessCLIQuota] {
    guard let store else { return [:] }
    guard connected != nil || efforts != nil else { return store.quotasByKind }
    let command =
      connected.map(\.customAdapterCommand) ?? efforts?.probeSource(.agy)?.customAdapterCommand
    let adapter =
      connected
      ?? store.agyAdapterCommandProvider(command).map { adapter in
        efforts.map { adapter.inDirectory($0.folder()) } ?? adapter
      }
    var quotas = store.quotasByKind
    quotas[.agy] = store.displayedAgyQuota(command: command, adapter: adapter)
    return quotas
  }

  func refresh(in store: HarnessUsageStore?, manual: Bool) {
    let source = efforts?.probeSource(.agy)
    store?.refresh(
      force: manual, isManual: manual,
      customAdapterCommands: source.map { [.agy: $0.customAdapterCommand] } ?? [:],
      workspaceId: source?.workspaceId, connectedAgy: connected)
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
        return HarnessUsageTargetState(
          activeKind: summary?.kind,
          activeModel: summary?.model,
          contextUsage: stream.isLive ? stream.displayedContextUsage : nil,
          location: stream.workingLocation,
          modelHints: summary?.kind == .claude
            ? stream.displayedSession.map {
              HarnessQuotaModelHints(claudeChoice: $0.currentModelChoice)
            } : nil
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
