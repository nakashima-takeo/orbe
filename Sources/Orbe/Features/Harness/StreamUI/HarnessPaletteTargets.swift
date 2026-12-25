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
  case rejected(String)
}

@MainActor
enum HarnessModelTargetApply {
  case sync((HarnessModelTargetSelection) -> HarnessModelTargetResult)
  case async((HarnessModelTargetSelection) async -> HarnessModelTargetResult)
}

@MainActor
enum HarnessApprovalPolicyTargetApply {
  case sync((HarnessApprovalPolicy) -> HarnessSetApprovalPolicyResult)
  case async((HarnessApprovalPolicy) async -> HarnessSetApprovalPolicyResult)
}

@MainActor
struct HarnessModelPaletteTarget {
  let readState: () -> HarnessModelTargetState?
  let initialCatalog: HarnessModelCatalogSnapshot
  let refreshCatalog: () -> HarnessModelCatalogSnapshot
  let applySelection: HarnessModelTargetApply
  let openAdapterSettings: (HarnessAgentKind) -> Void
  let usageStore: HarnessUsageStore?
  let modelProbeStore: HarnessModelProbeStore?
  let previewNow: Date?
  let isDraft: Bool
  var policy = HarnessFallbackPolicyReader()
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
  let applyPolicy: HarnessApprovalPolicyTargetApply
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
          stream.sessions.first { $0.id == stream.activeDisplayedSessionId }
          ?? stream.sessions.first { $0.id == stream.rootSessionId }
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
