struct InstructionQueue: Equatable {
  let tab: TabRef
  let items: [Mac.QueuedInstruction]
  let isOpen: Bool
  let note: String?
}

extension InstructionQueue {
  @MainActor init?(_ detail: Detail, in state: AppState) {
    guard let ref = detail.tab, let tab = state.macs.all.tab(ref), !tab.queued.isEmpty else {
      return nil
    }
    self.init(
      tab: ref, items: tab.queued, isOpen: state.openQueue == ref && tab.queued.count > 1,
      note: tab.isInProgress ? nil : "次にターンが完了すると、送信されます。")
  }
}
