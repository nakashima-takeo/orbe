import Foundation

@testable import Orbe

func makeAgentRecordRoots(in base: URL) throws -> AgentRecordRoots {
  let roots = AgentRecordRoots(
    claude: base.appendingPathComponent("claude", isDirectory: true),
    codex: base.appendingPathComponent("codex", isDirectory: true),
    agy: base.appendingPathComponent("agy", isDirectory: true))
  for dir in [
    roots.claudeProjectsDir, roots.codexHistoryURL.deletingLastPathComponent(),
    roots.agyAnnotationsDir, roots.agyBrainDir,
  ] {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  return roots
}

func agyTranscriptURL(_ sessionId: String, in roots: AgentRecordRoots) -> URL {
  roots.agyBrainDir.appendingPathComponent(
    "\(sessionId)/.system_generated/logs/transcript_full.jsonl")
}
