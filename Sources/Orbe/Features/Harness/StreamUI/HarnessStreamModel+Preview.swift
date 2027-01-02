import Foundation

extension HarnessStreamModel {
  struct PreviewSource {
    let screenMode: HarnessStreamScreenMode
    let cwd: String
    let sessions: [HarnessStreamSessionSummary]
    var entriesBySession: [String: [HarnessEntry]]
    let pendingBySession: [String: [HarnessPendingEntry]]
    let activeGroupsByParent: [String: [HarnessGroupTracker.GroupSnapshot]]
    let inquiries: [HarnessInquiry]
    let waitsBySession: [String: [HarnessWait]]
    var isLiveOverride: Bool?
    var hasRunningTurn = false
    var isRootTurnRunning = false
    var isModelSwitching = false
    var nextTurnModel: HarnessNextTurnModel?
    var pendingEffort: String?
    var approvalPolicy: HarnessApprovalPolicy = .auto
    var isApprovalPolicySwitching = false
    var hasUnappliedStrictApprovalDowngrade = false
    var queuedHumanInputs: [HarnessQueuedInput] = []
    var refusesSteering = false
    var previewNow: Date?
    var previewTurnStartedAt: Date?
    var contextUsageBySession: [String: HarnessContextUsage] = [:]
    var workingLocation: HarnessWorkingLocation?
    var fileReferenceStore = HarnessFileReferenceStore(fileExists: { _ in false })
    var draftPresentation: HarnessDraftPresentation?
    var isFreshConnecting = false
    var isFreshFailure = false
    var trustRequest: HarnessTrustRequest?
    var pendingFirstInput: HarnessHumanInput?
    var connectingStartedAt: Date?
    var rootExhaustedStop: HarnessFallbackExhaustedDetail?
    var stashItems: [HarnessStashItem] = []
    var rewindSelection: HarnessRewindSelection?
    var rewindSubmission: HarnessRewindSubmission?

    var queuesHumanInput: Bool {
      hasRunningTurn || isModelSwitching || isApprovalPolicySwitching
    }

    var acceptsSteering: Bool { hasRunningTurn && !refusesSteering }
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
    trustRequest: HarnessTrustRequest? = nil,
    rootExhaustedStop: HarnessFallbackExhaustedDetail? = nil,
    stashItems: [HarnessStashItem] = [],
    rewind: PreviewRewind? = nil,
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
      trustRequest: trustRequest,
      pendingFirstInput: fresh?.pendingFirstInput,
      connectingStartedAt: fresh?.connectingStartedAt,
      rootExhaustedStop: rootExhaustedStop,
      stashItems: stashItems,
      rewindSelection: rewind?.selection,
      rewindSubmission: rewind?.submission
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
    if let composerDraft = fresh?.composerDraft ?? rewind?.selection?.point.text {
      model.composer.replaceDraftProgrammatically(composerDraft, discardUndo: true)
    }
    return model
  }

  enum PreviewRewind {
    case selecting(HarnessRewindSelection)
    case submitting(HarnessRewindSubmission)

    var selection: HarnessRewindSelection? {
      if case .selecting(let selection) = self { selection } else { nil }
    }

    var submission: HarnessRewindSubmission? {
      if case .submitting(let submission) = self { submission } else { nil }
    }
  }

  struct PreviewFreshState {
    var presentation: HarnessDraftPresentation
    var isConnecting = false
    var isFailure = false
    var pendingFirstInput: HarnessHumanInput?
    var connectingStartedAt: Date?
    var composerDraft: String?
  }
}
