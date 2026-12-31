import XCTest

@testable import Orbe

final class AgentHookWiringTests: OrbeTestCase {
  private static let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("app/agent-plugin")

  private struct Entry {
    let matcher: String?
    let command: String
    let timeout: Int?

    private var tokens: [String] { command.split(separator: " ").map(String.init) }
    var isStatusReport: Bool { tokens.first?.hasSuffix("/hooks/orbe-agent-status.sh") == true }
    var arguments: [String] { Array(tokens.dropFirst()) }
    var agent: String? { arguments.first }
    var state: String { arguments.last ?? "" }
  }

  func testPermissionNotificationIsNarrowedByMatcher() throws {
    let entries = try XCTUnwrap(try definitions()["claude"]?["Notification"])
    XCTAssertFalse(entries.isEmpty)
    XCTAssertTrue(entries.allSatisfy { $0.matcher != nil })
  }

  func testToolWaitIsMatchedOnBothSides() throws {
    for cli in ["claude", "agy"] {
      let events = try XCTUnwrap(try definitions()[cli])
      XCTAssertEqual(
        try XCTUnwrap(events["PreToolUse"]).map(\.matcher),
        try XCTUnwrap(events["PostToolUse"]).map(\.matcher), cli)
    }
  }

  func testPostToolUseHasNoCatchAllEntry() throws {
    for cli in ["claude", "agy"] {
      let entries = try XCTUnwrap(try definitions()[cli]?["PostToolUse"])
      XCTAssertFalse(entries.contains { $0.matcher == nil }, cli)
    }
  }

  func testPostToolBatchIsWiredWithoutMatcher() throws {
    let entries = try XCTUnwrap(try definitions()["claude"]?["PostToolBatch"])
    XCTAssertFalse(entries.isEmpty)
    XCTAssertTrue(entries.allSatisfy { $0.matcher == nil })
  }

  func testSessionStartIsNarrowedToConversationStarts() throws {
    let entries = try XCTUnwrap(try definitions()["claude"]?["SessionStart"])
    XCTAssertEqual(entries.map(\.matcher), ["startup|resume|clear|fork"])
  }

  func testAnInterruptedTurnIsIdle() throws {
    for cli in ["claude", "codex"] {
      let entries = try XCTUnwrap(try definitions()[cli]?["Interrupt"])
      XCTAssertEqual(entries.map(\.state), ["idle"], cli)
      XCTAssertEqual(entries.map(\.matcher), [nil], cli)
    }
  }

  func testATurnThatEndsInAnAPIErrorIsDoneExceptAUsageLimit() throws {
    let claude = try XCTUnwrap(try definitions()["claude"])
    let failure = try XCTUnwrap(claude["StopFailure"])
    XCTAssertEqual(failure.map(\.state), ["done"])
    let kinds = try XCTUnwrap(failure.first?.matcher).split(separator: "|").map(String.init)
    XCTAssertTrue(kinds.contains("server_error"))
    XCTAssertFalse(kinds.contains("rate_limit"))
    let quota = try XCTUnwrap(claude["Notification"]).filter {
      $0.matcher == "quota_auto_resume_disabled"
    }
    XCTAssertEqual(quota.map(\.state), ["done"])
  }

  func testEveryReportedStateIsOneOrbeUnderstands() throws {
    let understood = Set(AgentStateIcon.Kind.allCases.map(\.state)).union(["clear"])
    for (cli, events) in try definitions() {
      for (event, entries) in events {
        for entry in entries where entry.isStatusReport {
          XCTAssertTrue(understood.contains(entry.state), "\(cli) の \(event): \(entry.state)")
        }
      }
    }
  }

  func testOnlyClaudeWaitsForTheAnswerToEveryPermissionRequest() throws {
    let waiting = try definitions().mapValues { events in
      events.mapValues { $0.filter { !$0.isStatusReport } }.filter { !$0.value.isEmpty }
    }
    XCTAssertEqual(waiting.filter { !$0.value.isEmpty }.map(\.key), ["claude"])
    XCTAssertEqual(waiting["claude"]?.map(\.key), ["PermissionRequest"])
    let entries = try XCTUnwrap(waiting["claude"]?["PermissionRequest"])
    XCTAssertEqual(
      entries.map(\.command), [#""${CLAUDE_PLUGIN_ROOT}"/hooks/orbe-agent-request.sh claude"#])
    XCTAssertEqual(entries.map(\.matcher), [nil])
    XCTAssertEqual(entries.map(\.timeout), [86_400], "省くと、claude が 10 分で打ち切る")
  }

  func testIdleOnStartMatchesTheCatalog() throws {
    let definitions = try definitions()
    for cli in AgentCatalog.supported {
      let events = try XCTUnwrap(definitions[cli], "\(cli) の hook 定義が無い")
      let wired = events["SessionStart"]?.contains { $0.state == "idle" } ?? false
      XCTAssertEqual(AgentCatalog.reportsIdleOnStart(cli), wired, cli)
    }
    XCTAssertFalse(AgentCatalog.reportsIdleOnStart("bash"))
  }

  func testEachDefinitionPassesItsOwnAgentName() throws {
    for (cli, events) in try definitions() {
      for (event, entries) in events {
        for entry in entries {
          XCTAssertEqual(entry.agent, cli, "\(cli) の \(event)")
        }
      }
    }
  }

  private func definitions() throws -> [String: [String: [Entry]]] {
    var out: [String: [String: [Entry]]] = [:]
    let files = [
      ("claude", "plugins/orbe-agent/hooks/claude-hooks.json"),
      ("codex", "codex/orbe-agent/hooks/codex-hooks.json"),
    ]
    for (cli, path) in files {
      let hooks = try XCTUnwrap(try json(path)["hooks"] as? [String: [[String: Any]]])
      out[cli] = hooks.mapValues { $0.map(Self.entry) }
    }
    let agy = try XCTUnwrap(
      try json("plugins/orbe-agent/hooks.json")["orbe-agent"] as? [String: [[String: Any]]])
    out["agy"] = agy.mapValues { $0.map(Self.entry) }
    return out
  }

  private static func entry(_ element: [String: Any]) -> Entry {
    guard let hooks = element["hooks"] as? [[String: Any]] else {
      return Entry(
        matcher: nil, command: element["command"] as? String ?? "",
        timeout: element["timeout"] as? Int)
    }
    return Entry(
      matcher: element["matcher"] as? String,
      command: hooks.first?["command"] as? String ?? "",
      timeout: hooks.first?["timeout"] as? Int)
  }

  private func json(_ relativePath: String) throws -> [String: Any] {
    let data = try Data(contentsOf: Self.packageRoot.appendingPathComponent(relativePath))
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
}
