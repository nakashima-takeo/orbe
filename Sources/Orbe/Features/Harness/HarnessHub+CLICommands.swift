import Foundation

extension HarnessHub {
  func recordAvailableCommands(of session: HarnessSession) {
    guard !closing, let commands = session.connection?.latestAvailableCommands else { return }
    store?.updateCLICommands(commands, kind: session.kind, cwd: cwd)
  }

  func onSessionCommandsUpdated(_ session: HarnessSession) {
    guard !closing else { return }
    recordAvailableCommands(of: session)
    notify(.sessionsChanged)
  }

  func storedCommands(for kind: HarnessAgentKind) -> [HarnessACPAvailableCommand] {
    store?.loadCLICommands(kind: kind, cwd: cwd) ?? []
  }
}
