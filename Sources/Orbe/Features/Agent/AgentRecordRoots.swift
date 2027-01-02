import Foundation

struct AgentRecordRoots: Equatable {
  let claudeProjectsDir: URL
  let claudeHistoryURL: URL
  let codexSessionIndexURL: URL
  let codexHistoryURL: URL
  let codexConfigURL: URL
  let agyAnnotationsDir: URL
  let agyBrainDir: URL
  let agySettingsURL: URL

  static var override: AgentRecordRoots?

  static func current() -> AgentRecordRoots { override ?? userDefault() }

  static func userDefault() -> AgentRecordRoots {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return AgentRecordRoots(
      claude: home.appendingPathComponent(".claude", isDirectory: true),
      codex: home.appendingPathComponent(".codex", isDirectory: true),
      agy: home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true))
  }

  init(claude: URL, codex: URL, agy: URL) {
    claudeProjectsDir = claude.appendingPathComponent("projects", isDirectory: true)
    claudeHistoryURL = claude.appendingPathComponent("history.jsonl")
    codexSessionIndexURL = codex.appendingPathComponent("session_index.jsonl")
    codexHistoryURL = codex.appendingPathComponent("history.jsonl")
    codexConfigURL = codex.appendingPathComponent("config.toml")
    agyAnnotationsDir = agy.appendingPathComponent("annotations", isDirectory: true)
    agyBrainDir = agy.appendingPathComponent("brain", isDirectory: true)
    agySettingsURL = agy.appendingPathComponent("settings.json")
  }
}
