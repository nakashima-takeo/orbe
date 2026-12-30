import Foundation

extension SessionController {
  @discardableResult
  func wakeTab(_ tab: WorkspaceTab, in ws: Workspace) -> Bool {
    guard !isTerminatingHarness else { return false }
    if tab.isTerminal, !tab.activated, !terminals.canStartTerminals {
      tab.terminalBody?.terminal.isAwaitingStart = true
      return true
    }
    let starts = !tab.activated
    guard store.recordMaterialization(of: tab, in: ws) else { return false }
    if starts { keep(tab) }
    return true
  }
}
