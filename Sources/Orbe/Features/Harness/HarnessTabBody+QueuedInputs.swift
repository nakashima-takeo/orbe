import Foundation

// 予約の並び。開き直したときに戻した予約は、次のターンが始まるまで受信箱に入れない。入れると、つないだだけで送られる。
@MainActor
extension HarnessTabBody {
  var queuedInputs: [HarnessQueuedInput] {
    guard case .live(let hub) = binding else { return [] }
    let restored = restoredInputs ?? []
    let canSendRestored = hub.canSendRestoredQueued
    return restored.map {
      HarnessQueuedInput(
        id: $0.id, shown: $0.text, isSendNowTarget: canSendRestored, isRestored: true)
    } + hub.queuedHumanInputs
  }

  // ジョブは、受信箱が空かどうかで成否を決める。
  func syncQueue() {
    guard case .live(let hub) = binding, !hub.isClosing else { return }
    guard !isHeldByJob else { return }
    if restoredInputs == nil {
      guard !isUsedByJobRun() else { return }
      let waiting = Set(hub.rootSession.inbox.map(\.id))
      restoredInputs = savedQueue().filter { !waiting.contains($0.id) }
    }
    if hub.rootSession.turn != nil, let restored = restoredInputs, !restored.isEmpty {
      hub.resumeQueued(restored)
      restoredInputs = []
    }
    let next = queuedInputs.filter { !$0.isBeingSent }.map {
      QueuedInstruction(id: $0.id, text: $0.shown)
    }
    if next != savedQueue() { saveQueue(next) }
  }

  func sendQueuedNow(_ id: UUID) {
    guard case .live(let hub) = binding, !hub.isClosing else { return }
    if restoredInputs?.contains(where: { $0.id == id }) == true {
      guard hub.canSendRestoredQueued, let restored = takeRestored(id) else { return }
      hub.sendRestoredQueued(restored)
    } else {
      hub.sendNow(id)
    }
  }

  func refusesCancel(of id: UUID) -> Bool {
    guard case .live(let hub) = binding else { return false }
    return hub.rootSession.refusesCancel(of: id)
  }

  func cancelQueued(_ id: UUID) -> Bool {
    guard case .live(let hub) = binding else { return false }
    return takeRestored(id) != nil || hub.cancelQueued(id)
  }

  private func takeRestored(_ id: UUID) -> QueuedInstruction? {
    guard let index = restoredInputs?.firstIndex(where: { $0.id == id }) else { return nil }
    let restored = restoredInputs?.remove(at: index)
    syncQueue()
    return restored
  }
}
