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
    fallbackPolicy: HarnessFallbackPolicyReader? = nil,
    workingLocation: HarnessWorkingLocation? = nil,
    fresh: PreviewFreshState? = nil,
    rootExhaustedStop: HarnessFallbackExhaustedDetail? = nil,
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
      approvalPolicy: fresh?.presentation.approvalPolicy ?? approvalPolicy,
      isApprovalPolicySwitching: isApprovalPolicySwitching,
      hasUnappliedStrictApprovalDowngrade: hasUnappliedStrictApprovalDowngrade,
      previewNow: previewNow,
      previewTurnStartedAt: previewTurnStartedAt,
      contextUsageBySession: contextUsageBySession,
      workingLocation: workingLocation,
      draftPresentation: fresh?.presentation,
      isFreshConnecting: fresh?.isConnecting ?? false,
      isFreshFailure: fresh?.isFailure ?? false,
      pendingFirstInput: fresh?.pendingFirstInput,
      connectingStartedAt: fresh?.connectingStartedAt,
      rootExhaustedStop: rootExhaustedStop
    )
    let model = HarnessStreamModel(
      preview: source, actions: actions, localization: localization, usageStore: usageStore)
    if let fallbackPolicy { model.fallbackPolicy = fallbackPolicy }
    if let inspectedSessionId {
      model.inspectSession(inspectedSessionId)
    }
    if expandAllLogs {
      model.toggleExpandAllLogs()
    }
    if let composerDraft = fresh?.composerDraft {
      model.composer.replaceDraftProgrammatically(composerDraft, discardUndo: true)
    }
    return model
  }

  /// 見本の 0 ターン目（ドラフト・初回接続中・初回失敗）の状態。
  struct PreviewFreshState {
    var presentation: HarnessDraftPresentation
    var isConnecting = false
    var isFailure = false
    var pendingFirstInput: String?
    var connectingStartedAt: Date?
    /// 入力欄に入れておく文。
    var composerDraft: String?
  }
}
