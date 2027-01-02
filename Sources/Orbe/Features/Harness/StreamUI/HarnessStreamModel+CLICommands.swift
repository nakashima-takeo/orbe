import Foundation

extension HarnessStreamModel {
  struct CLICommandSource {
    let kind: HarnessAgentKind
    let commands: [HarnessCLICommand]
  }

  var cliCommandSource: CLICommandSource? {
    if let kind = rewindSettings?.kind ?? nextTurnKind, kind != liveHub?.rootSession.kind {
      return savedCLICommandSource(of: kind)
    }
    if let root = liveHub?.rootSession {
      return CLICommandSource(kind: root.kind, commands: root.cliCommands)
    }
    guard
      let kind = draftPresentation?.activeKind
        ?? sessions.first(where: { $0.id == rootSessionId })?.kind
    else { return nil }
    return savedCLICommandSource(of: kind)
  }

  private var nextTurnKind: HarnessAgentKind? {
    liveHub.flatMap { $0.isRootTurnActive ? nil : $0.nextTurnModel?.selection.kind }
  }

  private func savedCLICommandSource(of kind: HarnessAgentKind) -> CLICommandSource {
    let available = actions.loadCLICommands(kind, resolvedCwdPath())
    return CLICommandSource(kind: kind, commands: kind.cliCommands(from: available))
  }
}
