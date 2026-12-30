import Foundation
import Observation

@Observable final class AttentionStore {
  private(set) var rows: [AttentionRow] = []
  private(set) var jobWaits: [JobWaitRow] = []

  var listRows: [AttentionRow] { AttentionSnapshot.listRows(rows) }
  var count: Int { listRows.count + jobWaits.count }
  var workingSummary: (count: Int, names: [String])? { AttentionSnapshot.workingSummary(rows) }

  enum TransientContent {
    case tab(AttentionRow)
    case job(JobNotice, status: String, others: String? = nil)
  }

  struct Transient {
    var content: TransientContent
    let arrivedAt: Date
    let arrivedCount: Int
    var expiresAt: Date
    var retracted = false

    var row: AttentionRow? {
      if case .tab(let row) = content { row } else { nil }
    }

    var jobNotice: JobNotice? {
      if case .job(let notice, _, _) = content { notice } else { nil }
    }

    var isShowing: Bool { !retracted && expiresAt > Date() }
  }
  var transient: Transient?

  func noteTransient(_ content: TransientContent, dwell: TimeInterval, now: Date = Date()) {
    transient = Transient(
      content: content, arrivedAt: now, arrivedCount: count,
      expiresAt: now.addingTimeInterval(dwell))
  }

  func apply(rows newRows: [AttentionRow]) {
    rows = newRows
    guard let transient, !transient.retracted, let row = transient.row else { return }
    guard let matched = listRows.first(where: { $0.tabId == row.tabId && $0.state == row.state })
    else {
      self.transient?.retracted = true
      return
    }
    if matched != row { self.transient?.content = .tab(matched) }
  }

  func apply(jobWaits newJobWaits: [JobWaitRow]) { jobWaits = newJobWaits }

  func transientClicked() { transient?.expiresAt = Date() }

  func waitEnded(_ wait: ConversationWait) {
    if transient?.jobNotice?.wait == wait { transient?.retracted = true }
  }
}
