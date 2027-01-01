enum RootTab: Equatable {
  case agents, workspaces
}

enum Route: Hashable {
  case detail(Subject)
  case newConversation(WorkspaceRef)
  case worktreeSources(Opening.Target)
  case settings(opening: Mac.ID? = nil)
  case addMac
  case confirmMac(Registration, failure: Registration.Failure? = nil)
}
