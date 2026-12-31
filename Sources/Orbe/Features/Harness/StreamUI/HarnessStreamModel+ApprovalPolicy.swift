import Foundation

extension HarnessStreamModel {
  func syncApprovalPolicyRuntimeFlags() {
    if let preview = previewSource {
      approvalPolicy = preview.approvalPolicy
      isApprovalPolicySwitching = preview.isApprovalPolicySwitching
      hasUnappliedStrictApprovalDowngrade = preview.hasUnappliedStrictApprovalDowngrade
    } else if let hub = liveHub {
      approvalPolicy = hub.approvalPolicy
      isApprovalPolicySwitching = hub.isApprovalPolicySwitching
      hasUnappliedStrictApprovalDowngrade = hub.hasUnappliedStrictApprovalDowngrade
    } else {
      approvalPolicy = deriveInactiveApprovalPolicy()
      isApprovalPolicySwitching = false
      hasUnappliedStrictApprovalDowngrade = false
    }
  }

  func openApprovalPolicyPalette() {
    guard canCompose, !hasActiveInquiry else { return }
    actions.onOpenApprovalPolicyPalette()
  }

  func elevateApprovalPolicyToNever() async -> HarnessSetApprovalPolicyResult {
    guard isLive, let hub = liveHub else {
      return .rejected("会話は終了しています。")
    }
    return await hub.setApprovalPolicy(.never)
  }

  func configurePreviewInteraction(
    isLive: Bool? = nil,
    hasRunningTurn: Bool = false,
    isModelSwitching: Bool = false,
    pendingEffort: String? = nil,
    approvalPolicy: HarnessApprovalPolicy? = nil,
    isApprovalPolicySwitching: Bool = false,
    hasUnappliedStrictApprovalDowngrade: Bool = false,
    queuedHumanInputs: [HarnessQueuedInput] = [],
    refusesSteering: Bool = false
  ) {
    guard var source = previewSource else { return }
    source.isLiveOverride = isLive
    source.hasRunningTurn = hasRunningTurn
    source.isModelSwitching = isModelSwitching
    source.pendingEffort = pendingEffort
    if let approvalPolicy { source.approvalPolicy = approvalPolicy }
    source.isApprovalPolicySwitching = isApprovalPolicySwitching
    source.hasUnappliedStrictApprovalDowngrade = hasUnappliedStrictApprovalDowngrade
    source.queuedHumanInputs = queuedHumanInputs
    source.refusesSteering = refusesSteering
    previewSource = source
    syncRuntimeSnapshot()
  }

  private func deriveInactiveApprovalPolicy() -> HarnessApprovalPolicy {
    guard let body = boundBody else { return .auto }
    switch body.binding {
    case .live(let hub):
      return hub.approvalPolicy
    case .saved(let saved, _), .awaitingJob(let saved):
      return saved.approvalPolicy
    case .failed:
      return body.lastFatalSnapshot?.approvalPolicy ?? .auto
    case .fresh(let draft, _, _):
      return draft.approvalPolicy
    case .dormant, .unavailable:
      return .auto
    }
  }
}
