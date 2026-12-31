import Foundation

extension SessionController {
  @MainActor
  func connect(_ access: RemoteAccess) {
    acceptsDeviceAnswers = { [weak access] in
      MainActor.assumeIsolated { access?.acceptsAnswers == true }
    }
    _ = access.addListener { [weak self] _ in
      guard let self, !acceptsDeviceAnswers() else { return }
      store.allTabs().map(\.tab).forEach(showHeldRequests)
    }
  }

  // サブエージェントの確認を、画面に出さずに、デバイスの答えを待たせるか。
  func holdsRequests(in tab: WorkspaceTab) -> Bool {
    acceptsDeviceAnswers() && tab !== attention.watchedTab
  }

  func showHeldRequestsInWatchedTab() {
    if let tab = attention.watchedTab { showHeldRequests(in: tab) }
  }

  // claude は、フックが終わると、確認を画面に出す。
  func showHeldRequests(in tab: WorkspaceTab) {
    release(tab.terminalBody?.showHeldRequests() ?? [])
  }

  func resetAgentState(of tab: WorkspaceTab) {
    showHeldRequests(in: tab)
    tab.resetAgentState()
  }

  func controlShowRequest(id: String) {
    release(terminal(raising: id)?.showHeldRequests { $0.id == id } ?? [])
  }

  func controlShowRequests(in tab: WorkspaceTab) -> ControlError? {
    showHeldRequests(in: tab)
    guard tab.terminalBody?.agent.awaitsScreen == true else { return nil }
    return ControlError(
      code: -32000,
      message: "confirmation not on the screen yet "
        + "(read the tab again, then answer it with send_key)")
  }

  private func release(_ ids: [String]) {
    for id in ids { requestHooks.removeValue(forKey: id)?.resume(.released) }
  }
}

extension WorkspaceTab {
  var hasHeldRequest: Bool { terminalBody?.agent.requests.hasHeld == true }
}
