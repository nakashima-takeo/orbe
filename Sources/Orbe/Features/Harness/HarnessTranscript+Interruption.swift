import Foundation

extension HarnessTranscript {
  func endsInsideTurn(before end: Int? = nil) -> Bool {
    for entry in committed[..<(end ?? committed.count)].reversed() {
      switch entry {
      case .delivered: return true
      case .outcome, .cancelled: return false
      default: continue
      }
    }
    return false
  }

  func undeliveredForNextTurn() -> [HarnessDelivery] {
    let indices = committed.indices.reversed().prefix { index in
      guard case .delivered(let items) = committed[index], !endsInsideTurn(before: index) else {
        return true
      }
      return items.count == 1 && items[0].isCLICommandInput
    }
    let undelivered = indices.lazy.compactMap { index -> [HarnessDelivery]? in
      if case .undelivered(let items) = self.committed[index] { items } else { nil }
    }.first
    let notice = indices.lazy.compactMap { index -> HarnessDelivery? in
      switch self.committed[index] {
      case .cancelled(let cause, _), .outcome(.cancelled(let cause)):
        HarnessMessages.notice(
          cause: cause, steeredInputs: self.inputsSteeredIntoInterruptedTurn(before: index))
      default: nil
      }
    }.first
    return (undelivered ?? []) + (notice.map { [$0] } ?? [])
  }

  func inputsSteeredIntoInterruptedTurn(before end: Int? = nil) -> [HarnessDeliveredItem] {
    var deliveries: [[HarnessDeliveredItem]] = []
    scan: for entry in committed[..<(end ?? committed.count)].reversed() {
      switch entry {
      case .delivered(let items):
        deliveries.append(items)
      case .cancelled, .outcome(.cancelled):
        if !deliveries.isEmpty { break scan }
      case .outcome:
        break scan
      default:
        continue
      }
    }
    return deliveries.reversed().dropFirst().flatMap { $0 }
  }
}
