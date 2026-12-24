import Foundation

/// 見本系（ギャラリー・フロー・プレビュー）が使う、ハブを持たない静止ストリーム画面の組み立て。
extension HarnessStreamModel {
  struct PreviewSource {
    let screenMode: HarnessStreamScreenMode
    let cwd: String
    let sessions: [HarnessStreamSessionSummary]
    let entriesBySession: [String: [HarnessEntry]]
    let pendingBySession: [String: [HarnessPendingEntry]]
    let activeGroupsByParent: [String: [HarnessGroupTracker.GroupSnapshot]]
    let inquiries: [HarnessInquiry]
    let waitsBySession: [String: [HarnessWait]]
    var isLiveOverride: Bool?
    var hasRunningTurn = false
    var isModelSwitching = false
    var approvalPolicy: HarnessApprovalPolicy = .auto
    var isApprovalPolicySwitching = false
    var hasUnappliedStrictApprovalDowngrade = false
    var queuedHumanInputs: [String] = []
    /// 固定時刻。非 `nil` のとき経過秒・光沢シマー・生成中キャレットを時間変化させず静止描画する。
    var previewNow: Date?
    /// プレビューセッションのターン開始時刻（経過秒の決定論的描画用）。
    var previewTurnStartedAt: Date?
    var contextUsageBySession: [String: HarnessContextUsage] = [:]
    var workingLocation: HarnessWorkingLocation?
    /// 会話に書かれたパスの実在確認。見本の表示が実行したマシンのファイルに左右されないよう、既定では何も実在しない。
    var fileReferenceStore = HarnessFileReferenceStore(fileExists: { _ in false })
    var draftPresentation: HarnessDraftPresentation?
    var isFreshConnecting = false
    var isFreshFailure = false
    var pendingFirstInput: HarnessHumanInput?
    var connectingStartedAt: Date?
    var rootExhaustedStop: HarnessFallbackExhaustedDetail?
    var stashItems: [HarnessStashItem] = []

    var queuesHumanInput: Bool {
      hasRunningTurn || isModelSwitching || isApprovalPolicySwitching
    }
  }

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
    fileReferenceStore: HarnessFileReferenceStore = HarnessFileReferenceStore(
      fileExists: { _ in false }),
    fresh: PreviewFreshState? = nil,
    rootExhaustedStop: HarnessFallbackExhaustedDetail? = nil,
    stashItems: [HarnessStashItem] = [],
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
      fileReferenceStore: fileReferenceStore,
      draftPresentation: fresh?.presentation,
      isFreshConnecting: fresh?.isConnecting ?? false,
      isFreshFailure: fresh?.isFailure ?? false,
      pendingFirstInput: fresh?.pendingFirstInput,
      connectingStartedAt: fresh?.connectingStartedAt,
      rootExhaustedStop: rootExhaustedStop,
      stashItems: stashItems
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
    var pendingFirstInput: HarnessHumanInput?
    var connectingStartedAt: Date?
    /// 入力欄に入れておく文。
    var composerDraft: String?
  }
}
