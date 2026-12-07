import Foundation

/// ハーネスタブの状態投影・`ControlEvent.agentState` 発行・エッジ通知の配線。
extension WindowController {
  func wireHarnessBody(_ body: HarnessTabBody, for tab: WorkspaceTab) {
    body.hostView.isHostOverlayPresented = { [weak self] in
      guard let self else { return false }
      return self.model.overlay != .none || self.browserMode == .full
    }
    body.onCwdSync = { [weak self, weak tab] in self?.syncHarnessCwd(tab) }
    body.onProjectionChange = { [weak self, weak tab] change in
      guard let self, let tab else { return }
      self.handleHarnessProjectionChange(change, for: tab)
    }
  }

  private func handleHarnessProjectionChange(
    _ change: HarnessTabBody.ProjectionChange,
    for tab: WorkspaceTab
  ) {
    let nextState = change.current?.state
    let stateChanged = change.previousState != nextState
    // 前面タブの同期 done 消費が再入するため、emit を先に確定して履歴順（done → idle）を守る。
    if stateChanged {
      let resolvedMessage = change.current?.message?.resolve(with: localization)
      ControlServer.shared.emit(
        .agentState(tabId: tab.id, state: nextState, message: resolvedMessage, sessionId: nil)
      )
    }
    consumeVisibleTabDone()
    if stateChanged, nextState == "waiting" || nextState == "done",
      let notification = agentNotification(for: tab)
    {
      deliver(notification)
    }
    refreshChrome()
  }
}
