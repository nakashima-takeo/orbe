import Foundation

/// 確認・許可ドックの独立状態モデル（ID 錨による問い合わせ追従・問別下書き・2 段確定・diff キャッシュ）。
@MainActor
@Observable
final class HarnessInquiryDockModel {
  struct QuestionItemDraft: Equatable {
    var selectedOptionIndex: Int?
    var checkedIndices: Set<Int> = []
    var cursorIndex: Int?
    var otherText = ""
  }

  struct QuestionInquiryDraft: Equatable {
    var currentQuestionIndex = 0
    var items: [QuestionItemDraft]
  }

  struct PermissionInquiryDraft: Equatable {
    var selectedButtonIndex: Int?
    var isRawInputExpanded = false
  }

  static let permissionClickGuardInterval: TimeInterval = 0.35

  @ObservationIgnored weak var stream: HarnessStreamModel?
  @ObservationIgnored var monotonicNow: () -> TimeInterval = {
    ProcessInfo.processInfo.systemUptime
  }
  @ObservationIgnored private var activeInquiryActivatedAt: TimeInterval?
  @ObservationIgnored private var permissionDiffCache = HarnessBoundedCache<
    HarnessDiffCacheKey, HarnessDiffResult
  >(limit: 32)

  private(set) var inquiries: [HarnessInquiry] = []
  private(set) var activeInquiryId: String?
  private(set) var questionDraftsById: [String: QuestionInquiryDraft] = [:]
  private(set) var permissionDraftsById: [String: PermissionInquiryDraft] = [:]
  private(set) var errorMessage: String?
  private(set) var otherTextProgrammaticSerial: UInt64 = 0
  private(set) var isElevatingApprovalPolicy = false

  var isApprovalPolicyBusy: Bool {
    stream?.isApprovalPolicySwitching == true || isElevatingApprovalPolicy
  }

  func attach(stream: HarnessStreamModel) {
    self.stream = stream
  }

  var activeInquiryIndex: Int? {
    guard let activeInquiryId else { return nil }
    return inquiries.firstIndex { $0.id == activeInquiryId }
  }

  var activeInquiry: HarnessInquiry? {
    guard let index = activeInquiryIndex else { return nil }
    return inquiries[index]
  }

  var isOtherInputAvailable: Bool {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind else {
      return false
    }
    let draft = questionDraft(for: inquiry.id, count: questions.count)
    guard questions.indices.contains(draft.currentQuestionIndex) else { return false }
    let question = questions[draft.currentQuestionIndex]
    let item = draft.items[draft.currentQuestionIndex]
    let otherIndex = question.options.count
    return question.multiSelect
      ? item.checkedIndices.contains(otherIndex)
      : item.selectedOptionIndex == otherIndex
  }

  /// ハブ側の問い合わせ一覧へ同期し、消滅した ID の下書きを自動掃除する。
  func sync(inquiries next: [HarnessInquiry]) {
    guard inquiries != next else { return }
    let previousActiveId = activeInquiryId
    inquiries = next
    let validIds = Set(next.map(\.id))
    if questionDraftsById.keys.contains(where: { !validIds.contains($0) }) {
      questionDraftsById = questionDraftsById.filter { validIds.contains($0.key) }
    }
    if permissionDraftsById.keys.contains(where: { !validIds.contains($0) }) {
      permissionDraftsById = permissionDraftsById.filter { validIds.contains($0.key) }
    }

    for inquiry in next {
      switch inquiry.kind {
      case .question(let questions):
        if questionDraftsById[inquiry.id]?.items.count != questions.count {
          questionDraftsById[inquiry.id] = QuestionInquiryDraft(
            currentQuestionIndex: 0,
            items: Array(repeating: QuestionItemDraft(), count: questions.count)
          )
        }
      case .permission:
        if permissionDraftsById[inquiry.id] == nil {
          permissionDraftsById[inquiry.id] = PermissionInquiryDraft()
        }
      }
    }

    if let current = activeInquiryId, validIds.contains(current) {
      // ID 錨を維持
    } else {
      activeInquiryId = next.first?.id
    }
    handleActiveInquiryChanged(from: previousActiveId)
  }

  func selectInquiry(forSession sessionId: String) {
    let previousActiveId = activeInquiryId
    if let match = inquiries.first(where: { $0.sessionId == sessionId }) {
      if activeInquiryId != match.id {
        stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
        activeInquiryId = match.id
      }
    } else if activeInquiryId == nil {
      activeInquiryId = inquiries.first?.id
    }
    handleActiveInquiryChanged(from: previousActiveId)
  }

  func cycleInquiry(delta: Int) {
    guard inquiries.count > 1, let current = activeInquiryIndex else { return }
    let previousActiveId = activeInquiryId
    stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
    let count = inquiries.count
    let nextIndex = (current + delta % count + count) % count
    activeInquiryId = inquiries[nextIndex].id
    handleActiveInquiryChanged(from: previousActiveId)
  }

  private func handleActiveInquiryChanged(from previousId: String?) {
    guard activeInquiryId != previousId else { return }
    errorMessage = nil
    otherTextProgrammaticSerial &+= 1
    activeInquiryActivatedAt = activeInquiryId == nil ? nil : monotonicNow()
    for targetId in [previousId, activeInquiryId].compactMap({ $0 }) {
      if var draft = permissionDraftsById[targetId], draft.selectedButtonIndex != nil {
        draft.selectedButtonIndex = nil
        permissionDraftsById[targetId] = draft
      }
    }
  }

  func questionDraft(for inquiryId: String, count: Int) -> QuestionInquiryDraft {
    if let existing = questionDraftsById[inquiryId], existing.items.count == count {
      return existing
    }
    return QuestionInquiryDraft(
      currentQuestionIndex: 0,
      items: Array(repeating: QuestionItemDraft(), count: count)
    )
  }

  func permissionDraft(for inquiryId: String) -> PermissionInquiryDraft {
    permissionDraftsById[inquiryId] ?? PermissionInquiryDraft()
  }

  func cachedDiff(oldText: String?, newText: String) -> HarnessDiffResult {
    let key = HarnessDiffCacheKey(oldText: oldText, newText: newText)
    return permissionDiffCache.value(for: key) {
      HarnessDiffBuilder.build(oldText: oldText, newText: newText)
    }
  }

  func selectQuestionTab(_ index: Int) {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind,
      questions.indices.contains(index)
    else { return }
    stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
    mutateQuestionDraft(inquiry.id, count: questions.count) { draft in
      draft.currentQuestionIndex = index
    }
    otherTextProgrammaticSerial &+= 1
    stream?.focusInquiryDock()
  }

  func selectSingleOption(at optionIndex: Int, focusOtherIfSelected: Bool) {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind else { return }
    let currentIdx = questionDraft(for: inquiry.id, count: questions.count).currentQuestionIndex
    guard questions.indices.contains(currentIdx) else { return }
    let question = questions[currentIdx]
    guard !question.multiSelect, optionIndex >= 0, optionIndex <= question.options.count else {
      return
    }
    mutateQuestionDraft(inquiry.id, count: questions.count) { draft in
      draft.items[currentIdx].selectedOptionIndex = optionIndex
    }
    errorMessage = nil
    if focusOtherIfSelected, optionIndex == question.options.count {
      stream?.focusDockOther()
    } else {
      stream?.focusInquiryDock()
    }
  }

  func toggleMultiOption(at optionIndex: Int, focusOtherIfChecked: Bool) {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind else { return }
    let currentIdx = questionDraft(for: inquiry.id, count: questions.count).currentQuestionIndex
    guard questions.indices.contains(currentIdx) else { return }
    let question = questions[currentIdx]
    guard question.multiSelect, optionIndex >= 0, optionIndex <= question.options.count else {
      return
    }
    var isOtherNowChecked = false
    mutateQuestionDraft(inquiry.id, count: questions.count) { draft in
      draft.items[currentIdx].cursorIndex = optionIndex
      if draft.items[currentIdx].checkedIndices.contains(optionIndex) {
        draft.items[currentIdx].checkedIndices.remove(optionIndex)
      } else {
        draft.items[currentIdx].checkedIndices.insert(optionIndex)
        if optionIndex == question.options.count { isOtherNowChecked = true }
      }
    }
    errorMessage = nil
    if focusOtherIfChecked, isOtherNowChecked {
      stream?.focusDockOther()
    } else {
      stream?.focusInquiryDock()
    }
  }

  func updateOtherText(_ text: String, inquiryId: String, questionIndex: Int) {
    guard let inquiry = inquiries.first(where: { $0.id == inquiryId }),
      case .question(let questions) = inquiry.kind,
      questions.indices.contains(questionIndex)
    else { return }
    mutateQuestionDraft(inquiryId, count: questions.count) { draft in
      draft.items[questionIndex].otherText = text
    }
    if activeInquiryId == inquiryId {
      errorMessage = nil
    }
  }

  func handleOtherTextCommit() {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind else { return }
    stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
    let draft = questionDraft(for: inquiry.id, count: questions.count)
    guard questions.indices.contains(draft.currentQuestionIndex) else { return }
    let trimmed = draft.items[draft.currentQuestionIndex].otherText.trimmingCharacters(
      in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    advanceOrSubmitQuestion(inquiryId: inquiry.id, questions: questions)
  }

  func handleOtherTextMoveUp() -> Bool {
    guard stream?.focusCoordinator.dockOtherTextView?.isCaretAtFirstVisualLine ?? true else {
      return false
    }
    stream?.focusInquiryDock()
    return true
  }

  func triggerPrimaryQuestionButton() {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind else { return }
    stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
    advanceOrSubmitQuestion(inquiryId: inquiry.id, questions: questions)
  }

  func togglePermissionRawInput() {
    guard let inquiry = activeInquiry, inquiry.isPermission else { return }
    var draft = permissionDraft(for: inquiry.id)
    if draft.isRawInputExpanded, let stream {
      stream.focusCoordinator.evacuateOtherInDock(in: stream.boundBody?.hostView)
    }
    draft.isRawInputExpanded.toggle()
    permissionDraftsById[inquiry.id] = draft
  }

  func submitPermissionFromClick(inquiryId: String, optionId: String) {
    guard !isApprovalPolicyBusy else { return }
    guard let inquiry = activeInquiry, inquiry.id == inquiryId, inquiry.isPermission else { return }
    if let activatedAt = activeInquiryActivatedAt,
      monotonicNow() - activatedAt < Self.permissionClickGuardInterval
    {
      return
    }
    submitAnswer(inquiryId: inquiry.id, answer: .permission(optionId: optionId))
  }

  /// 主窓単一関門（`firstResponder === dockFocusView`）から届くドック操作キーを処理する。
  func handleDockKey(_ key: HarnessDockKey, isRepeat: Bool) {
    if isRepeat, key.ignoresRepeat { return }
    guard let inquiry = activeInquiry else { return }
    switch inquiry.kind {
    case .question(let questions):
      handleQuestionDockKey(key, inquiryId: inquiry.id, questions: questions)
    case .permission(let permission):
      handlePermissionDockKey(key, inquiryId: inquiry.id, permission: permission)
    }
  }

  func setErrorMessage(_ message: String?) {
    errorMessage = message
  }

  func bumpOtherTextProgrammaticSerial() {
    otherTextProgrammaticSerial &+= 1
  }

  func updatePermissionDraft(_ inquiryId: String, draft: PermissionInquiryDraft) {
    permissionDraftsById[inquiryId] = draft
  }

  func mutateQuestionDraft(
    _ inquiryId: String,
    count: Int,
    _ mutate: (inout QuestionInquiryDraft) -> Void
  ) {
    var draft = questionDraft(for: inquiryId, count: count)
    mutate(&draft)
    questionDraftsById[inquiryId] = draft
  }

  func submitAnswer(inquiryId: String, answer: HarnessInquiryAnswer) {
    guard let stream else { return }
    if let failure = stream.submitInquiryAnswer(inquiryId: inquiryId, answer: answer) {
      errorMessage = failure
    } else {
      errorMessage = nil
    }
  }
}

extension HarnessInquiryDockModel {
  /// 許可確認ドックから「この会話は Allow all で続ける」へ昇格する（350ms 誤クリック保護・切替中一元抑止・ID 錨エラー帰属）。
  func elevateToNoConfirmationFromClick(inquiryId: String) {
    guard !isApprovalPolicyBusy, let stream, stream.isLive, stream.approvalPolicy != .never else {
      return
    }
    guard let inquiry = activeInquiry,
      inquiry.id == inquiryId,
      case .permission(let permission) = inquiry.kind,
      !permission.options.isEmpty
    else { return }
    if let activatedAt = activeInquiryActivatedAt,
      monotonicNow() - activatedAt < Self.permissionClickGuardInterval
    {
      return
    }
    isElevatingApprovalPolicy = true
    errorMessage = nil
    Task { @MainActor [weak self] in
      defer { self?.isElevatingApprovalPolicy = false }
      let result = await stream.elevateApprovalPolicyToNever()
      guard let self, self.activeInquiryId == inquiryId, self.stream?.isLive == true else { return }
      if case .rejected(let reason) = result {
        let fallback = stream.localization.string(.harnessApprovalPaletteErrorFallback)
        self.errorMessage = HarnessTextSanitizer.sanitizeErrorMessage(reason, fallback: fallback)
      }
    }
  }
}
