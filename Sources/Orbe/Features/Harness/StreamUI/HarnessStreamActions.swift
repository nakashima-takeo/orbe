import Foundation

struct HarnessStreamActions {
  var onRetryConnect: () -> Void = {}
  var onOpenAdapterSettings: (HarnessAgentKind?) -> Void = { _ in }
  var onOpenModelPalette: () -> Void = {}
  var onOpenEffortPalette: () -> Void = {}
  var onOpenApprovalPolicyPalette: () -> Void = {}
  var onOpenSessionsPalette: () -> Void = {}
  var onOpenUsagePopover: () -> Void = {}
  var onOpenStashPopover: () -> Void = {}
  var onOpenQueuePopover: () -> Void = {}
  var onSubmitFreshFirstInput: (_ input: HarnessHumanInput) -> Bool = { _ in false }
  var onCancelFreshConnect: () -> Void = {}
  var onSetDraftModel: (_ model: String?, _ kind: HarnessAgentKind) -> Void = { _, _ in }
  var onClearConnectFailure: () -> Void = {}
  var onTrustRepository: (_ scope: HarnessRepositoryScope) throws -> Void = { _ in }
  var loadInputHistory: (_ cwd: String) -> [String] = { _ in [] }
  var loadCLICommands: (HarnessAgentKind, String) -> [HarnessACPAvailableCommand] = { _, _ in [] }
  var loadTrustedSkills: @MainActor (_ cwd: String) async -> [HarnessExtensionRuntimeSkill] = { _ in
    []
  }
  var onStreamStateChanged: () -> Void = {}
  var onAdjustTextZoom: @MainActor (HarnessTextZoom.Adjustment) -> Void = { _ in }
  var onOpenFile: (_ request: HarnessFileOpenRequest, _ cwd: String) -> Void = { _, _ in }

  static let none = HarnessStreamActions()
}
