import Foundation

struct AttentionRow: Equatable {
  let tabId: Int
  let workspaceName: String
  let tabTitle: String
  let state: String
  let message: String?
  let stateChangedAt: Date
  let inquirySessionId: String?
  let inquiryCount: Int

  init(
    tabId: Int,
    workspaceName: String,
    tabTitle: String,
    state: String,
    message: String?,
    stateChangedAt: Date,
    inquirySessionId: String? = nil,
    inquiryCount: Int = 0
  ) {
    self.tabId = tabId
    self.workspaceName = workspaceName
    self.tabTitle = tabTitle
    self.state = state
    self.message = message
    self.stateChangedAt = stateChangedAt
    self.inquirySessionId = inquirySessionId
    self.inquiryCount = inquiryCount
  }
}

struct JobWaitRow: Equatable {
  let workspaceName: String
  let notice: JobNotice
}

enum AttentionSnapshot {
  static let attentionStates: Set<String> = ["waiting", "done", "working"]

  static func rows(
    of workspaces: [Workspace],
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) -> [AttentionRow] {
    var out: [AttentionRow] = []
    for ws in workspaces {
      for tab in ws.tabs where tab.activated {
        guard let row = row(of: tab, in: ws, localization: localization),
          attentionStates.contains(row.state)
        else { continue }
        out.append(row)
      }
    }
    return out.sorted {
      if $0.stateChangedAt != $1.stateChangedAt { return $0.stateChangedAt > $1.stateChangedAt }
      return $0.tabId > $1.tabId
    }
  }

  static func row(
    of tab: WorkspaceTab, in ws: Workspace, localization: LocalizationStore
  ) -> AttentionRow? {
    guard let status = tab.attentionStatus else { return nil }
    return AttentionRow(
      tabId: tab.id,
      workspaceName: ws.name,
      tabTitle: tab.displayTitle(workspaceRoot: ws.rootPath),
      state: status.state,
      message: status.state == "working" ? nil : status.message?.resolve(with: localization),
      stateChangedAt: status.stateChangedAt,
      inquirySessionId: status.inquirySessionId,
      inquiryCount: status.inquiryCount)
  }

  static func listRows(_ rows: [AttentionRow]) -> [AttentionRow] {
    rows.filter { $0.state != "working" }
  }

  static func workingSummary(_ rows: [AttentionRow]) -> (count: Int, names: [String])? {
    let working = rows.filter { $0.state == "working" }
    guard !working.isEmpty else { return nil }
    var seen = Set<String>()
    let names = working.map(\.workspaceName).filter { seen.insert($0).inserted }
    return (working.count, names)
  }

  static func elapsedLabel(from: Date, to: Date) -> String {
    let seconds = max(0, Int(to.timeIntervalSince(from)))
    if seconds < 60 { return "\(seconds)s" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h" }
    return "\(hours / 24)d"
  }
}
