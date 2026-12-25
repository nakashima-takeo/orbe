import Foundation

@Observable final class TabAddMenuModel {
  enum Row: Equatable {
    case agent(AgentLaunchOption)
    case shell
    case resumeSession
  }

  let workspaceId: UUID
  let tabId: Int
  private(set) var agents: [AgentLaunchOption] = []
  private(set) var defaultCommand: String?
  private(set) var canResumeSession = false
  private(set) var selected = 0
  var focusToken = 0
  var onLaunch: (AgentLaunchOption) -> Void = { _ in }
  var onShell: () -> Void = {}
  var onResumeSession: () -> Void = {}
  var onSetDefault: (AgentLaunchOption) -> Void = { _ in }
  var onDismiss: () -> Void = {}

  init(workspaceId: UUID, tabId: Int) {
    self.workspaceId = workspaceId
    self.tabId = tabId
  }

  var rows: [Row] { agents.map(Row.agent) + [.shell, .resumeSession] }

  func isDefault(_ agent: AgentLaunchOption) -> Bool { agent.command == defaultCommand }

  func isEnabled(_ row: Row) -> Bool {
    switch row {
    case .agent, .shell: true
    case .resumeSession: canResumeSession
    }
  }

  func setAgents(_ available: [AgentLaunchOption], defaultCommand: String?) {
    self.defaultCommand = defaultCommand
    agents = available.filter(isDefault) + available.filter { !isDefault($0) }
    selected = 0
  }

  func setCanResumeSession(_ canResume: Bool) {
    guard canResumeSession != canResume else { return }
    canResumeSession = canResume
    let rows = rows
    if rows.indices.contains(selected), !isEnabled(rows[selected]) {
      selected = rows.lastIndex(where: isEnabled) ?? 0
    }
  }

  func focus() { focusToken &+= 1 }

  func select(at index: Int) {
    let rows = rows
    guard rows.indices.contains(index), isEnabled(rows[index]) else { return }
    selected = index
  }

  func move(_ direction: Int) {
    let rows = rows
    let enabled = rows.indices.filter { isEnabled(rows[$0]) }
    guard !enabled.isEmpty else { return }
    let current = enabled.firstIndex(of: selected) ?? 0
    let count = enabled.count
    selected = enabled[((current + direction) % count + count) % count]
  }

  func activate() { activate(at: selected) }

  func activate(at index: Int) {
    let rows = rows
    guard rows.indices.contains(index), isEnabled(rows[index]) else { return }
    selected = index
    switch rows[index] {
    case .agent(let agent): onLaunch(agent)
    case .shell: onShell()
    case .resumeSession: onResumeSession()
    }
  }
}
