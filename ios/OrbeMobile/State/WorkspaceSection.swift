import Foundation

struct WorkspaceSection: Identifiable, Equatable {
  struct Row: Identifiable, Equatable {
    let id: TabRef
    let title: String
    let agent: String?
    let state: Mac.AgentState?
    let since: Date?
    let isDormant: Bool
    let isShell: Bool
  }

  let id: WorkspaceRef
  let name: String
  let path: String
  let mac: String?
  let tabs: [Row]

  static func sections(of macs: [Mac], selected: Mac.ID?, word: String) -> [WorkspaceSection] {
    let isSearching = !word.isEmpty
    func matches(_ text: String) -> Bool {
      !isSearching || text.range(of: word, options: .caseInsensitive) != nil
    }
    return macs.filter { isSearching || $0.id == selected }.flatMap { mac in
      (mac.listedContents?.workspaces ?? []).compactMap { workspace -> WorkspaceSection? in
        let isHit = matches(workspace.name) || matches(workspace.path)
        let tabs = (mac.listedContents?.tabs ?? []).filter {
          $0.workspaceID == workspace.id && (isHit || matches($0.title))
        }
        guard isHit || !tabs.isEmpty else { return nil }
        return WorkspaceSection(
          id: WorkspaceRef(mac: mac.id, id: workspace.id), name: workspace.name,
          path: workspace.path, mac: isSearching ? macs.label(for: mac) : nil,
          tabs: tabs.map {
            Row(
              id: TabRef(mac: mac.id, id: $0.id), title: $0.title, agent: $0.agent,
              state: $0.activity?.state, since: ($0.activity?.changedAt).map(mac.localTime),
              isDormant: $0.isDormant, isShell: $0.isShell)
          })
      }
    }
  }
}
