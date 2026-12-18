import Foundation

/// 見本系（ギャラリー・フロー・プレビュー）が使う、ハブを持たない静止ストリーム画面の組み立て。
extension HarnessStreamModel {
  static func preview(
    screenMode: HarnessStreamScreenMode,
    cwd: String = "/Users/demo/orbe",
    sessions: [HarnessStreamSessionSummary] = [],
    entriesBySession: [String: [HarnessEntry]] = [:],
    pendingBySession: [String: [HarnessPendingEntry]] = [:],
    activeGroupsByParent: [String: [HarnessGroupTracker.GroupSnapshot]] = [:],
    inquiries: [HarnessInquiry] = [],
    waitsBySession: [String: [HarnessWait]] = [:],
    inspectedSessionId: String? = nil,
    expandAllLogs: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    isApprovalPolicySwitching: Bool = false,
    hasUnappliedStrictApprovalDowngrade: Bool = false,
    previewNow: Date? = nil,
    previewTurnStartedAt: Date? = nil,
    contextUsageBySession: [String: HarnessContextUsage] = [:],
    usageStore: HarnessUsageStore? = nil,
    workingLocation: HarnessWorkingLocation? = nil,
    actions: HarnessStreamActions = .none,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) -> HarnessStreamModel {
    let source = PreviewSource(
      screenMode: screenMode,
      cwd: cwd,
      sessions: sessions,
      entriesBySession: entriesBySession,
      pendingBySession: pendingBySession,
      activeGroupsByParent: activeGroupsByParent,
      inquiries: inquiries,
      waitsBySession: waitsBySession,
      approvalPolicy: approvalPolicy,
      isApprovalPolicySwitching: isApprovalPolicySwitching,
      hasUnappliedStrictApprovalDowngrade: hasUnappliedStrictApprovalDowngrade,
      previewNow: previewNow,
      previewTurnStartedAt: previewTurnStartedAt,
      contextUsageBySession: contextUsageBySession,
      workingLocation: workingLocation
    )
    let model = HarnessStreamModel(
      preview: source, actions: actions, localization: localization, usageStore: usageStore)
    if let inspectedSessionId {
      model.inspectSession(inspectedSessionId)
    }
    if expandAllLogs {
      model.toggleExpandAllLogs()
    }
    return model
  }
}
