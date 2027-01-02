import Foundation

extension AppState {
  var openDetail: Detail? {
    guard case .detail(let subject) = path.last else { return nil }
    return shownDetail(of: subject)
  }

  var instructionInput: InstructionInput? {
    openDetail.flatMap { InstructionInput($0, in: self) }
  }

  func queuesInstruction(in tab: TabRef) -> Bool {
    self[instruction: tab].isQueued || macs.all.canQueue(in: tab)
  }

  func startWriting(in tab: TabRef) {
    writing = tab
    openQueue = nil
  }

  func closeKeyboard(in tab: TabRef) {
    if !isSending(.instruct(tab)) { stopWriting(in: tab) }
  }

  func stopWriting(in tab: TabRef) {
    if writing == tab, openDetail?.answerableRequest == nil { writing = nil }
  }

  func chooseAnswer() { writing = nil }

  func toggleQueue(of tab: TabRef) { openQueue = openQueue == tab ? nil : tab }

  func queue(
    _ draft: InstructionDraft, in tab: TabRef, attempt: UUID
  ) async throws(Failure) -> Outcome {
    switch try await macs.queue(draft.instruction, in: tab, attempt: attempt) {
    case .queued(isListed: true): return Outcome(notice: "予約しました", next: .stay)
    case .queued(isListed: false):
      return Outcome(alert: "予約は受け付けられましたが、一覧にはありません。会話を確認してください。", next: .stay)
    case .sent(let result):
      // 予約が待っていたターンの完了や、問い合わせへの答えでも状態は変わるので、結果が届く前の変化を、送った指示が始まった証拠にしない。
      return outcome(
        of: result, in: tab, since: changedAt(.instruct(tab)), text: draft.text)
    }
  }

  func cancel(_ instruction: QueuedRef) async {
    guard !isInProgress(.cancelQueued(instruction)) else { return }
    await perform(
      .cancelQueued(instruction), named: macs.all.tab(instruction.tab)?.title ?? ""
    ) { () throws(Failure) in
      switch try await macs.cancel(instruction) {
      case .cancelled: Outcome(progress: .accepted, next: .stay)
      case .gone:
        Outcome(alert: "予約はすでにありません。送信されている場合があるため、会話を確認してください。", next: .stay)
      case .unconfirmed: Outcome(alert: "取り消せたかを確認できません。会話を確認してください。", next: .stay)
      }
    }
  }
}
