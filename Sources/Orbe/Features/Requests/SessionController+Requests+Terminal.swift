import Foundation

extension SessionController {
  private static let raisingLimit: TimeInterval = 5

  func terminalRequests(in tab: WorkspaceTab) -> [OpenRequest] {
    guard let body = tab.terminalBody else { return [] }
    let raised = body.raisedRequests.requests.map {
      OpenRequest($0, hook: requestHooks[$0.id]?.request, tabId: tab.id)
    }
    guard !body.waitsForRequest || terminalWaits.isSettled(tab.id) else { return raised }
    return raised + [OpenRequest(terminal: tab, localization: localization)].compactMap(\.self)
  }

  func reviewWait(of tab: WorkspaceTab) {
    let body = tab.terminalBody
    terminalWaits.update(tab.id, since: body?.waitsForRequest == true ? body?.uncoveredSince : nil)
  }

  func requestsDidEnd(_ ended: [RaisedRequests.Ended]) {
    for request in ended {
      requestEndings.record([request.id], request.ending)
      requestHooks.removeValue(forKey: request.id)?.resume(.released)
    }
  }

  func closeRequests(of tabs: [WorkspaceTab]) {
    for tab in tabs {
      let requests = tab.terminalBody?.raisedRequests.requests ?? []
      requestsDidEnd(requests.map { RaisedRequests.Ended(id: $0.id, ending: .closed) })
      terminalWaits.update(tab.id, since: nil)
    }
  }

  @MainActor
  func controlAwaitRequestAnswer(
    _ request: ClaudeRequest, id: String
  ) async -> WaitingRequestHook.Outcome {
    let connection = UUID()
    let cancelLimit = clock.schedule(clock.now() + Self.raisingLimit, .main) { [weak self] in
      if self?.terminal(raising: id) == nil { self?.release(connection, of: id, .released) }
    }
    defer { cancelLimit() }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard !Task.isCancelled else { return continuation.resume(returning: .disconnected) }
        let hook = WaitingRequestHook(connection: connection, request: request) {
          continuation.resume(returning: $0)
        }
        requestHooks.updateValue(hook, forKey: id)?.resume(.released)
        ControlServer.shared.remoteStateDidChange()
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.release(connection, of: id, .disconnected) }
    }
  }

  func controlEndRequest(id: String) {
    terminal(raising: id)?.endRequest(id, .agentEnded)
  }

  func terminal(raising id: String) -> TerminalTabBody? {
    store.allTabs().lazy.compactMap(\.tab.terminalBody).first {
      $0.raisedRequests.requests.contains { $0.id == id }
    }
  }

  private func release(
    _ connection: UUID, of id: String, _ outcome: WaitingRequestHook.Outcome
  ) {
    guard requestHooks[id]?.connection == connection else { return }
    requestHooks.removeValue(forKey: id)?.resume(outcome)
    ControlServer.shared.remoteStateDidChange()
  }
}

extension TerminalTabBody {
  // 確認の始まりを、待ちと別に報告するエージェントの待ち。
  fileprivate var waitsForRequest: Bool {
    guard let agent = agentSlot.session?.command, agentReport?.state == "waiting" else {
      return false
    }
    return AgentCatalog.profile(agent)?.programStatus.decides == .hookGaps
  }

  var awaitedRequest: RaisedRequest? {
    waitsForRequest ? raisedRequests.awaited(during: agentRun) : nil
  }

  fileprivate var uncoveredSince: Date? {
    agentReport.flatMap { raisedRequests.uncoveredSince($0, during: agentRun) }
  }
}
