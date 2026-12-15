import Foundation

/// `HarnessStreamModel` の承認ポリシー投影・パレット開封・確認ドック昇格操作。
extension HarnessStreamModel {
  func syncApprovalPolicyRuntimeFlags() {
    if let preview = previewSource {
      approvalPolicy = preview.approvalPolicy
      isApprovalPolicySwitching = preview.isApprovalPolicySwitching
    } else if let hub = liveHub {
      approvalPolicy = hub.approvalPolicy
      isApprovalPolicySwitching = hub.isApprovalPolicySwitching
    } else {
      approvalPolicy = deriveInactiveApprovalPolicy()
      isApprovalPolicySwitching = false
    }
  }

  func openApprovalPolicyPalette() {
    guard isLive else { return }
    actions.onOpenApprovalPolicyPalette()
  }

  func elevateApprovalPolicyToNever() async -> HarnessSetApprovalPolicyResult {
    guard isLive, let hub = liveHub else {
      return .rejected("会話は終了しています。")
    }
    return await hub.setApprovalPolicy(.never)
  }

  private func deriveInactiveApprovalPolicy() -> HarnessApprovalPolicy {
    guard let body = boundBody else { return .auto }
    switch body.binding {
    case .live(let hub):
      return hub.approvalPolicy
    case .saved(let saved, _):
      return saved.approvalPolicy
    case .failed:
      return body.lastFatalSnapshot?.approvalPolicy ?? .auto
    case .dormant, .fresh, .unavailable:
      return .auto
    }
  }
}
