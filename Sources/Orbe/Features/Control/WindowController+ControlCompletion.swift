import AppKit

extension WindowController {
  func controlCompletionUpdate(tabId: Int, buffer: String, cursor: Int) {
    guard let tab = store.listedTab(id: tabId) else { return }
    surfaceView(of: tab)?.completionUpdate(buffer: buffer, cursor: cursor, cwd: tab.cwd)
  }

  func controlCompletionAccept(tabId: Int?, advance: Bool) -> Result<Any, ControlError> {
    guard let tab = tabId.flatMap(store.listedTab(id:)) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    guard tab.isTerminal else { return .failure(ControlServer.notATerminalTab) }
    guard let applied = surfaceView(of: tab)?.completionAccept(advance: advance) else {
      return .success(["buffer": NSNull()])
    }
    return .success(["buffer": applied.buffer, "cursor": applied.cursor])
  }

  func controlCompletionEnd(tabId: Int) {
    store.listedTab(id: tabId).flatMap(surfaceView(of:))?.completionEnd()
  }
}
