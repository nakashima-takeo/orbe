import Foundation

extension HarnessInquiryDockModel {
  func formattedAnswer(for question: HarnessUserQuestion, draft: QuestionItemDraft) -> String? {
    let otherIndex = question.options.count
    let trimmedOther = draft.otherText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !question.multiSelect {
      guard let selected = draft.selectedOptionIndex else { return nil }
      if selected == otherIndex {
        return trimmedOther.isEmpty ? nil : trimmedOther
      }
      guard question.options.indices.contains(selected) else { return nil }
      return question.options[selected].label
    }
    var parts: [String] = []
    for (idx, option) in question.options.enumerated() where draft.checkedIndices.contains(idx) {
      parts.append(option.label)
    }
    if draft.checkedIndices.contains(otherIndex), !trimmedOther.isEmpty {
      parts.append(trimmedOther)
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  func isQuestionAnswered(
    at index: Int, in inquiryId: String, questions: [HarnessUserQuestion]
  ) -> Bool {
    let draft = questionDraft(for: inquiryId, count: questions.count)
    guard questions.indices.contains(index), draft.items.indices.contains(index) else {
      return false
    }
    return formattedAnswer(for: questions[index], draft: draft.items[index]) != nil
  }

  func canTriggerPrimaryQuestionButton(
    inquiryId: String, questions: [HarnessUserQuestion]
  ) -> Bool {
    guard !questions.isEmpty else { return false }
    let draft = questionDraft(for: inquiryId, count: questions.count)
    let idx = draft.currentQuestionIndex
    guard questions.indices.contains(idx) else { return false }
    if questions.count > 1, idx < questions.count - 1 {
      return isQuestionAnswered(at: idx, in: inquiryId, questions: questions)
    }
    return questions.indices.allSatisfy {
      isQuestionAnswered(at: $0, in: inquiryId, questions: questions)
    }
  }

  func advanceOrSubmitQuestion(inquiryId: String, questions: [HarnessUserQuestion]) {
    guard !questions.isEmpty else { return }
    let draft = questionDraft(for: inquiryId, count: questions.count)
    let idx = draft.currentQuestionIndex
    guard questions.indices.contains(idx) else { return }
    guard isQuestionAnswered(at: idx, in: inquiryId, questions: questions) else { return }

    if questions.count > 1, idx < questions.count - 1 {
      mutateQuestionDraft(inquiryId, count: questions.count) { $0.currentQuestionIndex = idx + 1 }
      ensureInitialSelectionForCurrentTab(inquiryId: inquiryId)
      armConfirmGuard()
      bumpOtherTextProgrammaticSerial()
      stream?.focusInquiryDock()
      return
    }
    if let firstMissing = questions.indices.first(where: {
      !isQuestionAnswered(at: $0, in: inquiryId, questions: questions)
    }) {
      mutateQuestionDraft(inquiryId, count: questions.count) {
        $0.currentQuestionIndex = firstMissing
      }
      ensureInitialSelectionForCurrentTab(inquiryId: inquiryId)
      armConfirmGuard()
      bumpOtherTextProgrammaticSerial()
      stream?.focusInquiryDock()
      return
    }
    let answers = questions.indices.compactMap {
      formattedAnswer(for: questions[$0], draft: draft.items[$0])
    }
    guard answers.count == questions.count else { return }
    stream?.collapseEmptyComposerIfNeeded(movingToOther: false)
    submitAnswer(inquiryId: inquiryId, answer: .question(answers: answers))
  }

  func handleQuestionDockKey(
    _ key: HarnessDockKey,
    inquiryId: String,
    questions: [HarnessUserQuestion]
  ) {
    let draft = questionDraft(for: inquiryId, count: questions.count)
    let qIdx = draft.currentQuestionIndex
    guard questions.indices.contains(qIdx) else { return }
    let question = questions[qIdx]
    let totalRows = question.options.count + 1

    switch key {
    case .up:
      moveQuestionSelection(inquiryId: inquiryId, questions: questions, qIdx: qIdx, delta: -1)
    case .down:
      moveQuestionSelection(inquiryId: inquiryId, questions: questions, qIdx: qIdx, delta: 1)
    case .left:
      if questions.count > 1, qIdx > 0 { selectQuestionTab(qIdx - 1) }
    case .right:
      if questions.count > 1, qIdx + 1 < questions.count { selectQuestionTab(qIdx + 1) }
    case .digit(let digitIndex):
      guard digitIndex < totalRows else { return }
      if question.multiSelect {
        toggleMultiOption(at: digitIndex, focusOtherIfChecked: false)
      } else {
        selectSingleOption(at: digitIndex, focusOtherIfSelected: false)
      }
    case .space:
      handleQuestionSpace(inquiryId: inquiryId, questions: questions, qIdx: qIdx)
    case .confirm:
      guard !isConfirmGuardActive else { return }
      handleQuestionConfirm(inquiryId: inquiryId, questions: questions, qIdx: qIdx)
    }
  }

  /// 確認カード本体（`.dock`）での `Esc` を種別・優先順に従って解決する（350ms ガード中は抑止）。
  func handleDockEscape() {
    guard !isConfirmGuardActive, let inquiry = activeInquiry else { return }
    switch inquiry.kind {
    case .question:
      stream?.interruptConversation()
    case .permission(let permission):
      guard !isApprovalPolicyBusy else { return }
      if let rejectOnce = permission.options.first(where: { $0.kind == .rejectOnce }) {
        submitAnswer(inquiryId: inquiry.id, answer: .permission(optionId: rejectOnce.optionId))
      } else if let rejectAlways = permission.options.first(where: { $0.kind == .rejectAlways }) {
        submitAnswer(inquiryId: inquiry.id, answer: .permission(optionId: rejectAlways.optionId))
      } else {
        stream?.interruptConversation()
      }
    }
  }

  private func moveQuestionSelection(
    inquiryId: String, questions: [HarnessUserQuestion], qIdx: Int, delta: Int
  ) {
    let question = questions[qIdx]
    let total = question.options.count + 1
    mutateQuestionDraft(inquiryId, count: questions.count) { draft in
      if question.multiSelect {
        let current = draft.items[qIdx].cursorIndex
        let next = current.map { ($0 + delta + total) % total } ?? (delta > 0 ? 0 : total - 1)
        draft.items[qIdx].cursorIndex = next
      } else {
        let current = draft.items[qIdx].selectedOptionIndex
        let next = current.map { ($0 + delta + total) % total } ?? (delta > 0 ? 0 : total - 1)
        draft.items[qIdx].selectedOptionIndex = next
      }
    }
    setErrorMessage(nil)
  }

  private func handleQuestionSpace(
    inquiryId: String, questions: [HarnessUserQuestion], qIdx: Int
  ) {
    let question = questions[qIdx]
    if question.multiSelect {
      let cursor = questionDraft(for: inquiryId, count: questions.count).items[qIdx].cursorIndex
      toggleMultiOption(at: cursor ?? 0, focusOtherIfChecked: false)
    } else if questionDraft(for: inquiryId, count: questions.count).items[qIdx].selectedOptionIndex
      == nil
    {
      selectSingleOption(at: 0, focusOtherIfSelected: false)
    }
  }

  private func handleQuestionConfirm(
    inquiryId: String, questions: [HarnessUserQuestion], qIdx: Int
  ) {
    let question = questions[qIdx]
    let item = questionDraft(for: inquiryId, count: questions.count).items[qIdx]
    let otherIdx = question.options.count
    let otherEmpty = item.otherText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if !question.multiSelect {
      guard let selected = item.selectedOptionIndex else { return }
      if selected == otherIdx, otherEmpty {
        stream?.focusDockOther()
        return
      }
      advanceOrSubmitQuestion(inquiryId: inquiryId, questions: questions)
    } else {
      if item.checkedIndices.contains(otherIdx), otherEmpty {
        stream?.focusDockOther()
        return
      }
      if item.cursorIndex == otherIdx, item.checkedIndices.isEmpty {
        toggleMultiOption(at: otherIdx, focusOtherIfChecked: true)
        return
      }
      advanceOrSubmitQuestion(inquiryId: inquiryId, questions: questions)
    }
  }

  func handlePermissionDockKey(
    _ key: HarnessDockKey,
    inquiryId: String,
    permission: HarnessPermissionInquiry
  ) {
    guard !isApprovalPolicyBusy else { return }
    let count = permission.options.count
    guard count > 0 else { return }
    var draft = permissionDraft(for: inquiryId)
    switch key {
    case .left, .up:
      draft.selectedButtonIndex =
        draft.selectedButtonIndex.map { ($0 - 1 + count) % count } ?? (count - 1)
      updatePermissionDraft(inquiryId, draft: draft)
    case .right, .down:
      draft.selectedButtonIndex =
        draft.selectedButtonIndex.map { ($0 + 1) % count } ?? 0
      updatePermissionDraft(inquiryId, draft: draft)
    case .digit(let idx):
      guard idx < count else { return }
      draft.selectedButtonIndex = idx
      updatePermissionDraft(inquiryId, draft: draft)
    case .space:
      if draft.selectedButtonIndex == nil {
        draft.selectedButtonIndex = 0
        updatePermissionDraft(inquiryId, draft: draft)
      }
    case .confirm:
      guard !isConfirmGuardActive else { return }
      guard let selected = draft.selectedButtonIndex,
        permission.options.indices.contains(selected)
      else { return }
      submitAnswer(
        inquiryId: inquiryId,
        answer: .permission(optionId: permission.options[selected].optionId)
      )
    }
  }

  func handleOtherTextCommit(inquiryId: String) {
    guard !isConfirmGuardActive else { return }
    guard let inquiry = activeInquiry, inquiry.id == inquiryId,
      case .question(let questions) = inquiry.kind
    else { return }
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

  func triggerPrimaryQuestionButton(inquiryId: String) {
    guard !isConfirmGuardActive else { return }
    guard let inquiry = activeInquiry, inquiry.id == inquiryId,
      case .question(let questions) = inquiry.kind
    else { return }
    stream?.focusCoordinator.dockOtherTextView?.confirmComposition()
    advanceOrSubmitQuestion(inquiryId: inquiry.id, questions: questions)
  }

  /// 確認カード内の「中断」ボタン（質問常設・許可 0 件時）クリック口（350ms 誤操作保護・ID 錨一致照合）。
  func interruptFromClick(inquiryId: String) {
    guard !isConfirmGuardActive else { return }
    guard let inquiry = activeInquiry, inquiry.id == inquiryId else { return }
    stream?.interruptConversation()
  }

  func openSourceSession(_ sessionId: String) {
    guard let stream else { return }
    stream.collapseEmptyComposerIfNeeded(movingToOther: false)
    stream.inspectSession(sessionId)
  }

  func togglePermissionRawInput() {
    guard let inquiry = activeInquiry, inquiry.isPermission else { return }
    stream?.collapseEmptyComposerIfNeeded(movingToOther: false)
    var draft = permissionDraft(for: inquiry.id)
    if draft.isRawInputExpanded, let stream {
      stream.focusCoordinator.evacuateOtherInDock(in: stream.boundBody?.hostView)
    }
    draft.isRawInputExpanded.toggle()
    updatePermissionDraft(inquiry.id, draft: draft)
  }

  func submitPermissionFromClick(inquiryId: String, optionId: String) {
    guard !isApprovalPolicyBusy, !isConfirmGuardActive else { return }
    guard let inquiry = activeInquiry, inquiry.id == inquiryId, inquiry.isPermission else { return }
    stream?.collapseEmptyComposerIfNeeded(movingToOther: false)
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

  /// 許可確認ドックから「以降すべて自動許可」へ昇格する（350ms 誤操作保護・切替中一元抑止・ID 錨エラー帰属）。
  func elevateToNoConfirmationFromClick(inquiryId: String) {
    guard !isApprovalPolicyBusy, !isConfirmGuardActive, let stream, stream.isLive,
      stream.approvalPolicy != .never
    else { return }
    guard let inquiry = activeInquiry,
      inquiry.id == inquiryId,
      case .permission(let permission) = inquiry.kind,
      !permission.options.isEmpty
    else { return }
    stream.collapseEmptyComposerIfNeeded(movingToOther: false)
    setElevatingApprovalPolicy(true)
    setErrorMessage(nil)
    Task { @MainActor [weak self] in
      defer { self?.setElevatingApprovalPolicy(false) }
      let result = await stream.elevateApprovalPolicyToNever()
      guard let self, self.activeInquiryId == inquiryId, self.stream?.isLive == true else { return }
      if case .rejected(let reason) = result {
        let fallback = stream.localization.string(.harnessApprovalPaletteErrorFallback)
        self.setErrorMessage(
          HarnessTextSanitizer.sanitizeErrorMessage(reason, fallback: fallback))
      }
    }
  }
}
