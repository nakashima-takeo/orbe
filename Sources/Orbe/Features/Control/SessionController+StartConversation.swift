import Foundation
import OrbeRemoteWire

extension SessionController {
  static let agentsNotDetected = ControlError(
    code: -32000, message: "agents not detected yet; retry shortly")
  private static let conversationStartLimit: Duration = .seconds(15)

  private enum ConversationOpening {
    case opened(WorkspaceTab)
    case refused(L10nKey)
  }

  func controlStartOptions(workspaceId: UUID) throws(ControlError) -> StartOptions {
    let workspace = try workspaces[startWorkspaceIndex(workspaceId)]
    guard agentLauncher.hasResolvedCatalog else {
      throw Self.agentsNotDetected
    }
    let defaultOption = resolveGUIAgentState(in: workspace).defaultOption
    return StartOptions(
      agents: startOptions(in: workspace).map {
        StartOptions.Agent(id: $0.command, isDefault: $0 == defaultOption)
      })
  }

  func controlStartConversation(
    _ request: StartConversationRequest
  ) throws(ControlError) -> RemoteRequestLog.Started<StartConversationReply> {
    let index = try startWorkspaceIndex(request.workspaceId)
    switch openConversation(request, workspaceIndex: index) {
    case .opened(let tab):
      return RemoteRequestLog.Started(
        ifInterrupted: StartConversationReply(outcome: .unknown, tabId: tab.id)
      ) {
        let start = await self.conversationStart(
          of: tab, terminalLimit: Self.conversationStartLimit)
        return StartConversationReply(start, tabId: tab.id)
      }
    case .refused(let reason):
      let reply = StartConversationReply(outcome: .failed, message: localization.string(reason))
      return RemoteRequestLog.Started(ifInterrupted: reply) { reply }
    }
  }

  private func startWorkspaceIndex(_ id: UUID) throws(ControlError) -> Int {
    guard let index = workspaces.firstIndex(where: { $0.id == id }) else {
      throw ControlError(code: -32004, message: "workspace not found")
    }
    return index
  }

  private func openConversation(
    _ request: StartConversationRequest, workspaceIndex index: Int
  ) -> ConversationOpening {
    let workspace = workspaces[index]
    guard !isTerminatingHarness else { return .refused(.conversationStartQuitting) }
    guard agentLauncher.hasResolvedCatalog else { return .refused(.conversationStartDetecting) }
    guard let option = startOptions(in: workspace).first(where: { $0.command == request.agent })
    else { return .refused(.conversationStartAgentUnavailable) }
    guard ControlDirectory.exists(workspace.rootPath) else { return .refused(.wsFolderMissing) }
    guard !option.isCLI || terminals.canStartTerminals else {
      return .refused(.conversationStartTerminalsUnavailable)
    }
    guard
      let opened = launchConversation(
        option, workspaceIndex: index, cwd: workspace.rootPath, firstInput: request.prompt,
        selection: .unselected)
    else { return .refused(.conversationStartQuitting) }
    opened.tab.harnessBody?.autoResendsFirstInput = false
    return .opened(opened.tab)
  }

  private func startOptions(in workspace: Workspace) -> [AgentLaunchOption] {
    resolveGUIAgentState(in: workspace).options.filter {
      $0.isCLI || canLaunchHarness(in: workspace)
    }
  }

  private func canLaunchHarness(in workspace: Workspace) -> Bool {
    let (draft, inspection) = makeInitialDraft(for: workspace)
    if case .launch = inspection.resolveRootLaunch(for: draft) { return true }
    return false
  }
}

extension StartConversationReply {
  fileprivate init(_ start: ConversationStart, tabId: Int) {
    switch start {
    case .started: self.init(outcome: .started, tabId: tabId)
    case .blocked(let reason, let at):
      self.init(
        outcome: .notStarted, tabId: tabId, message: reason,
        stateChangedAt: at.map(RemoteTimestamp.init))
    case .timedOut: self.init(outcome: .notStarted, tabId: tabId)
    case .failed(let reason): self.init(outcome: .failed, tabId: tabId, message: reason)
    }
  }
}
