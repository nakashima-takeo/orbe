import Foundation

struct HarnessInterruptedInputs: Equatable {
  var unfinishedRequest: [HarnessDeliveredItem] = []
  var steered: [HarnessDeliveredItem] = []
}

extension BidirectionalCollection where Element == HarnessEntry {
  var lastUndelivered: [HarnessDelivery] {
    indicesSinceTurnStart.lazy.compactMap { index -> [HarnessDelivery]? in
      if case .undelivered(let items) = self[index] { items } else { nil }
    }.first ?? []
  }

  var undeliveredForNextTurn: [HarnessDelivery] {
    let notice = indicesSinceTurnStart.lazy.compactMap { index -> HarnessDelivery? in
      switch self[index] {
      case .cancelled(let cause, _), .outcome(.cancelled(let cause, _)):
        HarnessMessages.notice(cause: cause, inputs: self[...index].interruptedInputs)
      case .outcome(.failed(_, _, .some)):
        HarnessMessages.exhaustionNotice(inputs: self[...index].interruptedInputs)
      default: nil
      }
    }.first
    return lastUndelivered + (notice.map { [$0] } ?? [])
  }

  var interruptedInputs: HarnessInterruptedInputs {
    var deliveries: [[HarnessDeliveredItem]] = []
    var isUnfinished = false
    scan: for entry in reversed() {
      switch entry {
      case .delivered(let items, _):
        deliveries.append(items)
      case .outcome(.cancelled(.modelSwitchFailed, _)):
        if !deliveries.isEmpty { break scan }
        isUnfinished = true
      case .cancelled, .outcome(.cancelled), .outcome(.failed(_, _, .some)):
        if !deliveries.isEmpty { break scan }
      case .outcome:
        break scan
      default:
        continue
      }
    }
    return HarnessInterruptedInputs(
      unfinishedRequest: isUnfinished ? deliveries.last ?? [] : [],
      steered: deliveries.reversed().dropFirst().flatMap { $0 })
  }

  private var indicesSinceTurnStart: some Sequence<Index> {
    indices.reversed().prefix { index in
      guard case .delivered(let items, _) = self[index], !self[..<index].endsInsideTurn else {
        return true
      }
      return items.count == 1 && items[0].isCLICommandInput
    }
  }
}
