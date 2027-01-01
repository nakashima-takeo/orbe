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
    guard let usageStore else { return [:] }
    if let adapter = connectedAgy() {
      var quotas = usageStore.quotasByKind
      quotas[.agy] = usageStore.agyQuota(for: adapter)
      return quotas
    }
    return usageStore.launchQuotas(
      agyCommand: efforts?.probeSource(.agy)?.customAdapterCommand, cwd: efforts?.folder())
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
  let options: [HarnessEffortOption]?
  let recommended: String?
  var blocker: HarnessEffortChangeBlocker?
}

@MainActor
struct HarnessEffortPaletteTarget {
  let readState: () -> HarnessEffortTargetState?
  let applyEffort: HarnessTargetApply<String, HarnessSetEffortResult>
  let efforts: HarnessDefaultEffortSource
}

struct HarnessUsageTargetState: Equatable, Sendable {
  let activeKind: HarnessAgentKind?
  let activeModel: String?
  let contextUsage: HarnessContextUsage?
  let location: HarnessWorkingLocation?
}

@MainActor
struct HarnessUsageTarget {
  let readState: () -> HarnessUsageTargetState
  let usageStore: HarnessUsageStore?
  let previewNow: Date?
  var policy = HarnessFallbackPolicyReader()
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
          location: stream.workingLocation
        )
      },
      usageStore: stream.usageStore,
      previewNow: stream.previewNow,
      policy: stream.fallbackPolicy
    )
  }
}
