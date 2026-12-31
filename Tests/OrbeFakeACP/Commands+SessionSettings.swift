import Foundation

func settingsUpdateCommand(
  _ command: String, _ rest: String, _ server: FakeACPServer, _ session: FakeSession
) {
  switch command {
  case "!commands-update":
    server.sendAvailableCommands(sessionId: session.id, json: rest)
    return
  case "!effort-update":
    server.setSessionEffort(session, to: rest)
  default:
    server.setSessionModel(session, to: server.resolveModel(rest) ?? rest)
  }
  server.sendConfigUpdate(for: session)
}

extension FakeACPServer {
  func sendTurnEndPosition(sessionId: String) {
    guard config.sendsContextPositions, config.cliStyle != .agy else { return }
    sendUpdate(
      sessionId: sessionId,
      update: [
        "sessionUpdate": "cursor_update", "cursorId": "after:\(UUID().uuidString)",
        "capabilities": ["fork": [String: Any]()],
      ]
    )
  }

  func sendConfigUpdate(for session: FakeSession) {
    sendUpdate(
      sessionId: session.id,
      update: [
        "sessionUpdate": "config_option_update",
        "configOptions": makeConfigOptions(for: session),
      ]
    )
  }

  func sendAvailableCommands(sessionId: String, json: String) {
    guard
      let commands = try? JSONSerialization.jsonObject(
        with: Data(json.utf8), options: [.fragmentsAllowed])
    else { return }
    sendUpdate(
      sessionId: sessionId,
      update: ["sessionUpdate": "available_commands_update", "availableCommands": commands])
  }
}
