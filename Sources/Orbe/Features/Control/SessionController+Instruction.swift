import Foundation
import OrbeRemoteWire

extension SessionController {
  private static let resumeLimit: Duration = .seconds(60)
  private static let queueLimit = 10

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
      return try send(request, to: tab, body, in: workspace)
    case .harness(let body):
      return try send(request, to: tab, body, in: workspace)
    }
  }

  @MainActor
  func controlCancelInstruction(
    _ request: CancelInstructionRequest
  ) throws(ControlError) -> CancelInstructionReply {
    guard let tab = controlResolveTab(request.tabId) else {
      throw ControlError(code: -32004, message: "tab not found")
    }
    do {
      let isCancelled = try cancelQueuedInstruction(request.instructionId, of: tab)
      return CancelInstructionReply(outcome: isCancelled ? .cancelled : .notFound)
    } catch {
      throw Self.queueNotSaved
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
    _ request: SendInstructionRequest, to tab: WorkspaceTab, _ body: TerminalTabBody,
    in workspace: Workspace
  ) throws(ControlError) -> RemoteRequestLog.Started<SendInstructionReply> {
    guard case .dormant(let session) = body.agentSlot else {
      guard let refusal = body.instructionRefusal else {
        body.submit(request.text)
        return Self.settled(SendInstructionReply(outcome: .sent))
      }
      guard request.queue == true, case .busy = refusal, let conversation = tab.queuedConversation
      else { throw ControlError(refusal) }
      return try queue(for: tab) { () throws(ControlError) in
        let instruction = QueuedInstruction(id: request.requestId, text: request.text)
        do { try queuedInstructions.append(instruction, to: conversation) } catch {
          throw Self.queueNotSaved
        }
        return .queued
      }
    }
    guard terminals.canStartTerminals else {
      return failed(.conversationStartTerminalsUnavailable)
    }
    guard
      let resume = resumeCommand(
        for: session, in: body.launch.cwd, of: workspace, firstInput: request.text)
    else {
      guard agentLauncher.hasResolvedCatalog else { throw Self.agentsNotDetected }
      return failed(.conversationStartAgentUnavailable)
    }
    body.preparedResume = resume
    wakeHidden(tab, in: workspace)
    return awaitingStart(of: tab)
  }

  @MainActor
  private func send(
    _ request: SendInstructionRequest, to tab: WorkspaceTab, _ body: HarnessTabBody,
    in workspace: Workspace
  ) throws(ControlError) -> RemoteRequestLog.Started<SendInstructionReply> {
    guard body.acceptsInstruction else {
      guard request.queue == true, body.queuesInstruction, case .live(let hub) = body.binding
      else { throw Self.conversationUnavailable }
      return try queue(for: tab) { () throws(ControlError) in
        guard hub.queueHuman(request.text, id: request.requestId) else {
          throw Self.conversationUnavailable
        }
        return body.queuedInputs.contains { $0.id == request.requestId } ? .queued : .sent
      }
    }
    if case .live(let hub) = body.binding {
      guard hub.submitHuman(request.text) else { throw Self.conversationUnavailable }
      return Self.settled(SendInstructionReply(outcome: .sent))
    }
    body.setPendingFirstInput(.composer(request.text))
    if body.isDormant { wakeHidden(tab, in: workspace) } else { retryHarnessConnect(for: tab) }
    if !body.isConnecting { _ = body.takePendingFirstInput() }
    if case .fresh = body.binding { return failed(.conversationStartNotSaved) }
    return awaitingStart(of: tab)
  }

  @MainActor
  private func queue(
    for tab: WorkspaceTab, add: () throws(ControlError) -> SendInstructionReply.Outcome
  ) throws(ControlError) -> RemoteRequestLog.Started<SendInstructionReply> {
    guard queuedInstructions(of: tab).count < Self.queueLimit else {
      return Self.settled(
        SendInstructionReply(
          outcome: .failed, message: localization.format(.instructionQueueFull, Self.queueLimit)))
    }
    return Self.settled(SendInstructionReply(outcome: try add()))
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

  private static let queueNotSaved = ControlError(
    code: -32000, message: "cannot save the queued instructions")
}

extension SendInstructionReply {
  fileprivate init(_ start: ConversationStart) {
    switch start {
    case .started: self.init(outcome: .sent)
    case .blocked(let reason, _): self.init(outcome: .failed, message: reason)
    case .failed(let reason, _): self.init(outcome: .failed, message: reason)
    case .timedOut: self.init(outcome: .notStarted)
    }
  }
}
