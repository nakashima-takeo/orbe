import Foundation
import os

extension HarnessConversationStore {
  struct CLICommandsKey: Hashable {
    let kind: HarnessAgentKind
    let cwd: String
  }

  @discardableResult
  func updateCLICommands(
    _ commands: [HarnessACPAvailableCommand],
    kind: HarnessAgentKind,
    cwd: String,
    at: Date = Date()
  ) -> Bool {
    if let database {
      do {
        try database.transaction {
          try database.upsertCLICommands(
            commands, kind: kind, cwd: cwd,
            updatedAt: HarnessConversationPersistence.storedInstant(at),
            limit: retention.maxCLICommandLists)
        }
      } catch {
        Log.harness.warning(
          """
          failed to save CLI commands for \(kind.rawValue, privacy: .public): \
          \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
        faultIfBroken(error)
        return false
      }
    }
    cliCommands[CLICommandsKey(kind: kind, cwd: cwd)] = commands
    return true
  }

  func loadCLICommands(kind: HarnessAgentKind, cwd: String) -> [HarnessACPAvailableCommand] {
    let key = CLICommandsKey(kind: kind, cwd: cwd)
    if let commands = cliCommands[key] { return commands }
    guard let database else { return [] }
    do {
      let commands = try database.loadCLICommands(kind: kind, cwd: cwd) ?? []
      cliCommands[key] = commands
      return commands
    } catch {
      Log.harness.warning(
        """
        failed to load CLI commands for \(kind.rawValue, privacy: .public): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      faultIfBroken(error)
      return []
    }
  }
}
