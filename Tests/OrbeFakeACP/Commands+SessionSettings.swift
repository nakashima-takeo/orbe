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
  server.sendUpdate(
    sessionId: session.id,
    update: [
      "sessionUpdate": "config_option_update",
      "configOptions": server.makeConfigOptions(for: session),
    ]
  )
}

extension FakeACPServer {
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
