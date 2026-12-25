import Foundation
import Observation

@Observable final class AttentionStore {
  private(set) var rows: [AttentionRow] = []

  var listRows: [AttentionRow] { AttentionSnapshot.listRows(rows) }
  var count: Int { listRows.count }
  var workingSummary: (count: Int, names: [String])? { AttentionSnapshot.workingSummary(rows) }

  struct Transient {
    let row: AttentionRow
    let arrivedAt: Date
    let arrivedCount: Int
    var expiresAt: Date
    var retracted = false
  }
  var transient: Transient?

  func noteTransient(_ row: AttentionRow, dwell: TimeInterval, now: Date = Date()) {
    transient = Transient(
      row: row, arrivedAt: now, arrivedCount: count,
      expiresAt: now.addingTimeInterval(dwell))
  }

  func apply(rows newRows: [AttentionRow]) {
    rows = newRows
    guard let transient, !transient.retracted else { return }
    let projected = listRows.contains {
      $0.tabId == transient.row.tabId && $0.state == transient.row.state
    }
    if !projected { self.transient?.retracted = true }
  }
}
