import Foundation

func answerPrompt(server: FakeACPServer, session: FakeSession, text: String) -> PromptEnding {
  for (mention, script) in server.config.scriptsByMention where text.contains(mention) {
    emitChunk(
      server: server, sessionId: session.id, kind: "agent_message_chunk",
      text: shellOutput(of: script, in: session.cwd))
  }
  return runPromptScript(server: server, session: session, text: text)
}

private func shellOutput(of script: String, in directory: String) -> String {
  let process = Process()
  let output = Pipe()
  process.executableURL = URL(fileURLWithPath: "/bin/sh")
  process.arguments = ["-c", script]
  process.currentDirectoryURL = URL(fileURLWithPath: directory)
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = output
  do { try process.run() } catch { return "\(error)" }
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return String(bytes: data, encoding: .utf8) ?? ""
}
