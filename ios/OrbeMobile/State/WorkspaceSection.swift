import Foundation

struct WorkspaceSection: Identifiable, Equatable {
  struct Row: Identifiable, Equatable {
    let id: Subject
    let title: String
    let agent: String?
    let mark: Mark
    let note: Note
  }

  let id: WorkspaceRef
  let name: String
  let path: String
  let mac: String?
  let rows: [Row]
  var isClosed = false

  static func sections(of macs: [Mac], selected: Mac.ID?, word: String) -> [WorkspaceSection] {
    let isSearching = !word.isEmpty
    func matches(_ text: String) -> Bool {
      !isSearching || text.range(of: word, options: .caseInsensitive) != nil
    }
    return macs.filter { isSearching || $0.id == selected }.flatMap { mac in
      guard let contents = mac.listedContents else { return [WorkspaceSection]() }
      func rows(in workspace: Mac.Workspace.ID) -> [Row] {
        contents.tabs.filter { $0.workspaceID == workspace }.compactMap {
          Row($0, on: mac, contents)
        }
          + contents.starts.filter { $0.workspaceID == workspace }.compactMap {
            Row($0, on: mac, contents)
          }
      }
      let listed = contents.workspaces.compactMap { workspace -> WorkspaceSection? in
        let isHit = matches(workspace.name) || matches(workspace.path)
        let rows = rows(in: workspace.id).filter { isHit || matches($0.title) }
        guard isHit || !rows.isEmpty else { return nil }
        return WorkspaceSection(
          id: WorkspaceRef(mac: mac.id, id: workspace.id), name: workspace.name,
          path: workspace.path, mac: isSearching ? macs.label(for: mac) : nil, rows: rows)
      }
      let open = Set(contents.workspaces.map(\.id))
      let closed = contents.starts.filter { !open.contains($0.workspaceID) }
      let rows = closed.compactMap { Row($0, on: mac, contents) }.filter { matches($0.title) }
      guard let id = closed.first?.workspaceID, !rows.isEmpty else { return listed }
      return listed + [
        WorkspaceSection(
          id: WorkspaceRef(mac: mac.id, id: id), name: "", path: "", mac: nil, rows: rows,
          isClosed: true)
      ]
    }
  }
}

extension WorkspaceSection.Row {
  enum Mark: Equatable {
    case state(Mac.AgentState)
    case terminal(isShell: Bool)
    case warning
  }

  enum Note: Equatable {
    case since(Date?)
    case status(String)
  }
}

extension WorkspaceSection.Row {
  fileprivate init?(_ tab: Mac.Tab, on mac: Mac, _ contents: Mac.Contents) {
    let start = contents.start(of: tab).map { StartRef(mac: mac.id, id: $0.id) }
    if let start, contents.conversation(startedAs: start.id) != .tab(tab) { return nil }
    let heading = contents.heading(of: tab)
    self.init(
      id: start.map(Subject.start) ?? .tab(TabRef(mac: mac.id, id: tab.id)), title: heading.title,
      agent: heading.agent,
      mark: contents.stalledStart(of: tab) != nil
        ? .warning
        : (tab.activity?.state).map(Mark.state)
          ?? .terminal(isShell: tab.isShell && start == nil),
      note: tab.isDormant
        ? .status("休眠中") : .since((tab.activity?.changedAt).map(mac.localTime)))
  }

  fileprivate init?(_ start: Mac.Start, on mac: Mac, _ contents: Mac.Contents) {
    guard contents.conversation(startedAs: start.id) == .pending(start) else { return nil }
    let status =
      switch start.state {
      case .starting: "作成中"
      case .failed: "失敗"
      case .notStarted, .unknown: "不明"
      }
    self.init(
      id: .start(StartRef(mac: mac.id, id: start.id)), title: start.title, agent: start.agent,
      mark: start.state == .starting ? .state(.working) : .warning, note: .status(status))
  }
}
