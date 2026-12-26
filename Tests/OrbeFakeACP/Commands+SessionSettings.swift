import Foundation

func settingsUpdateCommand(
  _ command: String, _ rest: String, _ server: FakeACPServer, _ session: FakeSession
) {
  guard command == "!commands-update" else {
    return handleConfigUpdate(server: server, session: session, requested: rest)
  }
  server.sendAvailableCommands(sessionId: session.id, json: rest)
}

private func handleConfigUpdate(server: FakeACPServer, session: FakeSession, requested: String) {
  let nextModel = server.resolveModel(requested) ?? requested
  server.setSessionModel(session, to: nextModel)
  server.sendUpdate(
    sessionId: session.id,
    update: [
      "sessionUpdate": "config_option_update",
      "configOptions": server.makeConfigOptions(
        currentModel: nextModel, currentMode: server.currentMode(of: session)),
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
