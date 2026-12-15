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
      bumpOtherTextProgrammaticSerial()
      stream?.focusInquiryDock()
      return
    }
    let answers = questions.indices.compactMap {
      formattedAnswer(for: questions[$0], draft: draft.items[$0])
    }
    guard answers.count == questions.count else { return }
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
      handleQuestionConfirm(inquiryId: inquiryId, questions: questions, qIdx: qIdx)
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
      guard let selected = draft.selectedButtonIndex,
        permission.options.indices.contains(selected)
      else { return }
      submitAnswer(
        inquiryId: inquiryId,
        answer: .permission(optionId: permission.options[selected].optionId)
      )
    }
  }
}
