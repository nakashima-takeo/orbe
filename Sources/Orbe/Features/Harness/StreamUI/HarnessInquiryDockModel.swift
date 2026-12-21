import Foundation

/// 確認・許可ドックの独立状態モデル（ID 錨による問い合わせ追従・問別下書き・遅延初期選択・単一 350ms ガード・diff キャッシュ）。
@MainActor
@Observable
final class HarnessInquiryDockModel {
  struct QuestionItemDraft: Equatable {
    var selectedOptionIndex: Int?
    var checkedIndices: Set<Int> = []
    var cursorIndex: Int?
    var otherText = ""
    var hasVisited = false
  }

  struct QuestionInquiryDraft: Equatable {
    var currentQuestionIndex = 0
    var items: [QuestionItemDraft]
  }

  struct PermissionInquiryDraft: Equatable {
    var selectedButtonIndex: Int?
    var isRawInputExpanded = false
  }

  static let confirmGuardInterval: TimeInterval = 0.35

  @ObservationIgnored weak var stream: HarnessStreamModel?
  @ObservationIgnored var monotonicNow: () -> TimeInterval = {
    ProcessInfo.processInfo.systemUptime
  }
  @ObservationIgnored private var confirmGuardActivatedAt: TimeInterval?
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

  func setElevatingApprovalPolicy(_ value: Bool) {
    isElevatingApprovalPolicy = value
  }

  var isApprovalPolicyBusy: Bool {
    stream?.isApprovalPolicySwitching == true || isElevatingApprovalPolicy
  }

  var isConfirmGuardActive: Bool {
    guard let activatedAt = confirmGuardActivatedAt else { return false }
    return monotonicNow() - activatedAt < Self.confirmGuardInterval
  }

  func armConfirmGuard() {
    confirmGuardActivatedAt = monotonicNow()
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

    var rebuiltQuestionIds: Set<String> = []
    for inquiry in next {
      switch inquiry.kind {
      case .question(let questions):
        if questionDraftsById[inquiry.id]?.items.count != questions.count {
          questionDraftsById[inquiry.id] = QuestionInquiryDraft(
            currentQuestionIndex: 0,
            items: Array(repeating: QuestionItemDraft(), count: questions.count)
          )
          rebuiltQuestionIds.insert(inquiry.id)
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
    if activeInquiryId != previousActiveId {
      handleActiveInquiryChanged(from: previousActiveId)
    } else if let currentId = activeInquiryId, let active = activeInquiry {
      switch active.kind {
      case .question:
        if rebuiltQuestionIds.contains(currentId) {
          ensureInitialSelectionForCurrentTab(inquiryId: currentId)
        }
      case .permission(let permission):
        syncActivePermissionSelection(inquiryId: currentId, permission: permission)
      }
    }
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
    if let previousId, var draft = permissionDraftsById[previousId],
      draft.selectedButtonIndex != nil
    {
      draft.selectedButtonIndex = nil
      permissionDraftsById[previousId] = draft
    }
    guard let newId = activeInquiryId, let inquiry = activeInquiry else {
      confirmGuardActivatedAt = nil
      return
    }
    armConfirmGuard()
    switch inquiry.kind {
    case .question:
      ensureInitialSelectionForCurrentTab(inquiryId: newId)
    case .permission(let permission):
      var draft = permissionDraft(for: newId)
      draft.selectedButtonIndex = permission.options.isEmpty ? nil : 0
      permissionDraftsById[newId] = draft
    }
  }

  /// 問タブ初回表示時の初期選択を適用する。未閲覧タブには触れず、選択肢 0 件時は自動展開しない。
  func ensureInitialSelectionForCurrentTab(inquiryId: String) {
    guard let inquiry = inquiries.first(where: { $0.id == inquiryId }),
      case .question(let questions) = inquiry.kind
    else { return }
    let draft = questionDraft(for: inquiryId, count: questions.count)
    let idx = draft.currentQuestionIndex
    guard questions.indices.contains(idx), !draft.items[idx].hasVisited else { return }
    let question = questions[idx]
    mutateQuestionDraft(inquiryId, count: questions.count) { d in
      d.items[idx].hasVisited = true
      guard !question.options.isEmpty else { return }
      if question.multiSelect {
        if d.items[idx].cursorIndex == nil {
          d.items[idx].cursorIndex = 0
        }
      } else if d.items[idx].selectedOptionIndex == nil {
        d.items[idx].selectedOptionIndex = 0
      }
    }
  }

  private func syncActivePermissionSelection(
    inquiryId: String,
    permission: HarnessPermissionInquiry
  ) {
    var draft = permissionDraft(for: inquiryId)
    let expected: Int?
    if permission.options.isEmpty {
      expected = nil
    } else if let current = draft.selectedButtonIndex,
      permission.options.indices.contains(current)
    {
      expected = current
    } else {
      expected = 0
    }
    if draft.selectedButtonIndex != expected {
      draft.selectedButtonIndex = expected
      permissionDraftsById[inquiryId] = draft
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
  func selectQuestionTab(_ index: Int) {
    guard let inquiry = activeInquiry, case .question(let questions) = inquiry.kind,
      questions.indices.contains(index)
    else { return }
    let previousIndex = questionDraft(for: inquiry.id, count: questions.count).currentQuestionIndex
    if previousIndex != index {
      stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
      mutateQuestionDraft(inquiry.id, count: questions.count) { draft in
        draft.currentQuestionIndex = index
      }
      ensureInitialSelectionForCurrentTab(inquiryId: inquiry.id)
      armConfirmGuard()
      otherTextProgrammaticSerial &+= 1
    }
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
}
