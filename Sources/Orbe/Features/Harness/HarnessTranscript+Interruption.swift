import Foundation

struct HarnessInterruptedInputs: Equatable {
  var request: [HarnessDeliveredItem] = []
  var steered: [HarnessDeliveredItem] = []
}

extension BidirectionalCollection where Element == HarnessEntry {
  var lastUndelivered: [HarnessDelivery] {
    indicesSinceTurnStart.lazy.compactMap { index -> [HarnessDelivery]? in
      if case .undelivered(let items) = self[index] { items } else { nil }
    }.first ?? []
  }

  var undeliveredForNextTurn: [HarnessDelivery] { lastUndelivered + noticesForNextTurn }

  var noticesForNextTurn: [HarnessDelivery] {
    indicesSinceTurnStart.reversed().compactMap(noticeOfStop).reduce(into: []) { notices, notice in
      if !notices.contains(where: { $0.shown == notice.text }) { notices.append(notice) }
    }
  }

  private func noticeOfStop(at index: Index) -> HarnessDelivery? {
    let preceding = self[..<index]
    switch self[index] {
    case .outcome(.cancelled(.modelSwitchFailed, _)) where !leavesRequestUnfinished(at: index):
      return nil
    case .cancelled(let cause, _), .outcome(.cancelled(let cause, _)):
      return HarnessMessages.notice(cause: cause, inputs: preceding.interruptedInputs)
    case .outcome(.failed(_, _, .some)):
      return HarnessMessages.exhaustionNotice(inputs: preceding.interruptedInputs)
    default:
      return nil
    }
  }

  var interruptedInputs: HarnessInterruptedInputs {
    guard endsInsideTurn else { return HarnessInterruptedInputs() }
    var deliveries: [[HarnessDeliveredItem]] = []
    scan: for entry in reversed() {
      switch entry {
      case .delivered(let items, _): deliveries.append(items)
      case .outcome, .cancelled: break scan
      default: continue
      }
    }
    return HarnessInterruptedInputs(
      request: deliveries.last ?? [], steered: deliveries.dropLast().reversed().flatMap { $0 })
  }

  var hasUnfinishedRequest: Bool {
    indicesSinceTurnStart.contains { leavesRequestUnfinished(at: $0) }
  }

  func leavesRequestUnfinished(at index: Index) -> Bool {
    guard case .outcome(.cancelled(.modelSwitchFailed, _)) = self[index] else { return false }
    for next in indices[index...].dropFirst() {
      switch self[next] {
      case .cancelled(.interrupt, _), .outcome(.cancelled(.interrupt, _)): return false
      default: if startsTurn(at: next) { return true }
      }
    }
    return true
  }

  private var indicesSinceTurnStart: some Sequence<Index> {
    indices.reversed().prefix { !startsTurn(at: $0) }
  }

  private func startsTurn(at index: Index) -> Bool {
    guard case .delivered(let items, _) = self[index], !self[..<index].endsInsideTurn else {
      return false
    }
    return items.count != 1 || !items[0].isCLICommandInput
  }
}
