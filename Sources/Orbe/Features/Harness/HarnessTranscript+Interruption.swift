import Foundation

extension BidirectionalCollection where Element == HarnessEntry {
  var lastUndelivered: [HarnessDelivery] {
    indicesSinceTurnStart.lazy.compactMap { index -> [HarnessDelivery]? in
      if case .undelivered(let items) = self[index] { items } else { nil }
    }.first ?? []
  }

  var undeliveredForNextTurn: [HarnessDelivery] {
    let notice = indicesSinceTurnStart.lazy.compactMap { index -> HarnessDelivery? in
      switch self[index] {
      case .cancelled(let cause, _), .outcome(.cancelled(let cause)):
        HarnessMessages.notice(
          cause: cause, steeredInputs: self[..<index].inputsSteeredIntoInterruptedTurn)
      case .outcome(.failed(_, _, .some)):
        HarnessMessages.exhaustionNotice(
          steeredInputs: self[..<index].inputsSteeredIntoInterruptedTurn)
      default: nil
      }
    }.first
    return lastUndelivered + (notice.map { [$0] } ?? [])
  }

  var inputsSteeredIntoInterruptedTurn: [HarnessDeliveredItem] {
    var deliveries: [[HarnessDeliveredItem]] = []
    scan: for entry in reversed() {
      switch entry {
      case .delivered(let items, _):
        deliveries.append(items)
      case .cancelled, .outcome(.cancelled), .outcome(.failed(_, _, .some)):
        if !deliveries.isEmpty { break scan }
      case .outcome:
        break scan
      default:
        continue
      }
    }
    return deliveries.reversed().dropFirst().flatMap { $0 }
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
