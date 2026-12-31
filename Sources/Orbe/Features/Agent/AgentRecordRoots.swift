import Foundation

struct AgentRecordRoots: Equatable {
  let claudeProjectsDir: URL
  let codexSessionIndexURL: URL
  let agyAnnotationsDir: URL

  static var override: AgentRecordRoots?

  static func current() -> AgentRecordRoots { override ?? userDefault() }

  static func userDefault() -> AgentRecordRoots {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return AgentRecordRoots(
      claudeProjectsDir: home.appendingPathComponent(".claude/projects", isDirectory: true),
      codexSessionIndexURL: home.appendingPathComponent(".codex/session_index.jsonl"),
      agyAnnotationsDir: home.appendingPathComponent(
        ".gemini/antigravity-cli/annotations", isDirectory: true))
  }
}
