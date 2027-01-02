struct InstructionInput: Equatable {
  let tab: TabRef
  let isQueued: Bool
  var note: String?
  var dismissing: StartRef?
  var canSend = true
  var canChooseAnswer = false
}

extension InstructionInput {
  @MainActor init?(_ detail: Detail, in state: AppState) {
    if case .content(_, .reply(let tab, let note, let start)) = detail.body {
      self.init(
        tab: tab, isQueued: state.queuesInstruction(in: tab), note: note, dismissing: start)
      return
    }
    guard let tab = detail.tab, let mac = state.macs.all[tab.mac], mac.offersQueue else {
      return nil
    }
    let canSend = state.macs.all.canQueue(in: tab)
    let reason: String?
    switch detail.body {
    case .content(_, .working) where canSend: reason = nil
    case _ where state.writing != tab: return nil
    case .request(_, _, let ending): reason = ending
    case .content(_, .answerOnMac(let text)), .content(_, .status(let text, _)): reason = text
    case .content: reason = nil
    case .start: return nil
    }
    self.init(
      tab: tab, isQueued: state.queuesInstruction(in: tab),
      note: reason ?? (canSend ? nil : Detail.notAcceptingText), canSend: canSend,
      canChooseAnswer: detail.answerableRequest != nil)
  }
}
