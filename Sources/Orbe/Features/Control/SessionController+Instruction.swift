import Foundation
import OrbeRemoteWire

extension SessionController {
  private static let resumeLimit: Duration = .seconds(60)

  @MainActor
  func controlSendInstruction(
    _ request: SendInstructionRequest
  ) throws(ControlError) -> RemoteRequestLog.Started<SendInstructionReply> {
    guard !isTerminatingHarness else { throw ControlServer.applicationTerminating }
    guard let ref = store.listedTabs().first(where: { $0.tab.id == request.tabId }) else {
      throw ControlError(code: -32004, message: "tab not found")
    }
    let (tab, workspace) = (ref.tab, workspaces[ref.workspaceIndex])
    switch tab.body {
    case .terminal(let body):
      return try send(request.text, to: tab, body, in: workspace)
    case .harness(let body):
      return try send(request.text, to: tab, body, in: workspace)
    }
  }

  @MainActor
  func controlMarkRead(_ request: MarkReadRequest) throws(ControlError) -> MarkReadReply {
    guard let tab = controlResolveTab(request.tabId) else {
      throw ControlError(code: -32004, message: "tab not found")
    }
    guard let status = tab.agentStatus, status.state == "done" || status.state == "idle",
      RemoteTimestamp(status.stateChangedAt) == request.stateChangedAt
    else { return MarkReadReply(outcome: .superseded) }
    tab.consumeDoneState()
    return MarkReadReply(outcome: .read)
  }

  @MainActor
  private func send(
    _ text: String, to tab: WorkspaceTab, _ body: TerminalTabBody, in workspace: Workspace
  ) throws(ControlError) -> RemoteRequestLog.Started<SendInstructionReply> {
    guard case .dormant(let session) = body.agentSlot else {
      if let refusal = body.instructionRefusal { throw ControlError(refusal) }
      body.submit(text)
      return Self.settled(SendInstructionReply(outcome: .sent))
    }
    guard terminals.canStartTerminals else {
      return failed(.conversationStartTerminalsUnavailable)
    }
    guard let resume = resumeCommand(for: session, in: workspace, firstInput: text) else {
      guard agentLauncher.hasResolvedCatalog else { throw Self.agentsNotDetected }
      return failed(.conversationStartAgentUnavailable)
    }
    body.preparedResume = resume
    wakeHidden(tab, in: workspace)
    return awaitingStart(of: tab)
  }

  @MainActor
  private func send(
    _ text: String, to tab: WorkspaceTab, _ body: HarnessTabBody, in workspace: Workspace
  ) throws(ControlError) -> RemoteRequestLog.Started<SendInstructionReply> {
    guard body.acceptsInstruction else { throw Self.conversationUnavailable }
    if case .live(let hub) = body.binding {
      guard hub.submitHuman(text) else { throw Self.conversationUnavailable }
      return Self.settled(SendInstructionReply(outcome: .sent))
    }
    body.setPendingFirstInput(.composer(text))
    if body.isDormant { wakeHidden(tab, in: workspace) } else { retryHarnessConnect(for: tab) }
    if !body.isConnecting { _ = body.takePendingFirstInput() }
    if case .fresh = body.binding { return failed(.conversationStartNotSaved) }
    return awaitingStart(of: tab)
  }

  private func awaitingStart(
    of tab: WorkspaceTab
  ) -> RemoteRequestLog.Started<SendInstructionReply> {
    RemoteRequestLog.Started(ifInterrupted: SendInstructionReply(outcome: .unknown)) { _ in
      SendInstructionReply(
        await self.conversationStart(of: tab, terminalLimit: Self.resumeLimit))
    }
  }

  private func failed(_ reason: L10nKey) -> RemoteRequestLog.Started<SendInstructionReply> {
    Self.settled(SendInstructionReply(outcome: .failed, message: localization.string(reason)))
  }

  private static func settled(
    _ reply: SendInstructionReply
  ) -> RemoteRequestLog.Started<SendInstructionReply> {
    RemoteRequestLog.Started(ifInterrupted: reply) { _ in reply }
  }

  private static let conversationUnavailable = ControlError(
    code: -32000, message: "conversation not accepting instructions")
}

extension SendInstructionReply {
  fileprivate init(_ start: ConversationStart) {
    switch start {
    case .started: self.init(outcome: .sent)
    case .blocked(let reason, _): self.init(outcome: .failed, message: reason)
    case .failed(let reason): self.init(outcome: .failed, message: reason)
    case .timedOut: self.init(outcome: .notStarted)
    }
  }
}
