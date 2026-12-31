import Foundation
import XCTest

@testable import Orbe

final class OrbeCliAgentPromptProcessTests: OrbeTestCase {
  private static let sessionId = "fake-session-0001"
  private static let waitTimeoutMs = 8000

  private func stageReportingClaude() throws -> FakeAgent {
    try stageFakeAgent(
      "claude",
      body: """
        printf '{"session_id":"\(Self.sessionId)"}' | "$ORBE_REPORT_BIN" claude idle
        while IFS= read -r line; do
          "$ORBE_REPORT_BIN" claude working </dev/null
          case "$line" in
            ask:*) printf '{"message":"%s"}' "${line#ask:}" | "$ORBE_REPORT_BIN" claude waiting ;;
            slow:*) sleep 10; printf '{"last_assistant_message":"reply:%s"}' "${line#slow:}" \\
              | "$ORBE_REPORT_BIN" claude done ;;
            quit) "$ORBE_REPORT_BIN" claude clear </dev/null ;;
            *) printf '{"last_assistant_message":"reply:%s"}' "$line" | "$ORBE_REPORT_BIN" claude done ;;
          esac
        done
        """)
  }

  private struct ReadySpawn {
    let control: ControlProcess
    let tab: Int
    let spawned: [String: Any]
  }

  private func spawnReady(file: StaticString = #filePath, line: UInt = #line) throws -> ReadySpawn {
    _ = try stageReportingClaude()
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "claude")
    let spawned = control.orbJSON(["agent", "spawn", "claude"], file: file, line: line)
    let tab = try XCTUnwrap(
      spawned["tabId"] as? Int, "spawn が tabId を返さない", file: file, line: line)
    XCTAssertEqual(
      spawned["ready"] as? Bool, true, "前提: 偽 claude の idle で ready", file: file, line: line)
    return ReadySpawn(control: control, tab: tab, spawned: spawned)
  }

  private func json(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws
    -> [String: Any]
  {
    let data = try XCTUnwrap(text.data(using: .utf8), file: file, line: line)
    return try XCTUnwrap(
      try JSONSerialization.jsonObject(with: data) as? [String: Any],
      "JSON オブジェクトとして読めない: \(text)", file: file, line: line)
  }

  func testSpawnWaitsForTheFirstIdleAndReportsTheSession() throws {
    let ready = try spawnReady()
    let (control, spawned) = (ready.control, ready.spawned)
    XCTAssertEqual(spawned["agentSessionId"] as? String, Self.sessionId, "idle 報告の session id")
    XCTAssertNotNil(spawned["seq"] as? Int, "seq は idle イベントの seq")
    XCTAssertNil(spawned["timedOut"], "ready なら timedOut は無い")

    let plain = control.orb(["agent", "spawn", "claude"])
    XCTAssertEqual(plain.status, 0, "ready で返れば exit 0: \(plain.stderr)")
    XCTAssertTrue(
      plain.stdout.hasPrefix("spawned claude in tab ")
        && plain.stdout.hasSuffix(" ready (session \(Self.sessionId))\n"),
      "人間向けの行は spawned … ready (session <id>): \(plain.stdout)")
  }

  func testSpawnWithAFirstInputWaitsForTheIdleButIsNotReady() throws {
    _ = try stageReportingClaude()
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "claude")

    let spawned = control.orbJSON(["agent", "spawn", "claude", "--text", "first"])
    XCTAssertEqual(spawned["ready"] as? Bool, false)
    XCTAssertEqual(spawned["agentSessionId"] as? String, Self.sessionId, "最初の idle まで待って返る")
    XCTAssertNil(spawned["timedOut"])
  }

  func testSpawnReadyTimeoutExits124ButKeepsTheLaunch() throws {
    _ = try stageFakeAgent("claude")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "claude")

    let json = control.orb(["agent", "spawn", "claude", "--timeout-ms", "300", "--json"])
    XCTAssertEqual(json.status, 124, "ready の時間切れは exit 124: \(json.stdout)\(json.stderr)")
    XCTAssertNoThrow(try self.json(json.stdout), "--json は result を stdout へ出す")

    let plain = control.orb(["agent", "spawn", "claude", "--timeout-ms", "300"])
    XCTAssertEqual(plain.status, 124)
    XCTAssertTrue(
      plain.stdout.hasPrefix("spawned claude in tab ") && !plain.stdout.contains(" ready"),
      "spawned 行は出すが ready は付かない: \(plain.stdout)")
    XCTAssertTrue(
      plain.stderr.contains("timed out waiting for the agent to become ready"),
      "理由は stderr へ: \(plain.stderr)")
  }

  func testPromptExitsZeroAndPrintsTheAgentsReply() throws {
    let ready = try spawnReady()
    let (control, tab) = (ready.control, ready.tab)

    let plain = control.orb([
      "agent", "prompt", "\(tab)", "--text", "hello", "--timeout-ms", "\(Self.waitTimeoutMs)",
    ])
    XCTAssertEqual(plain.status, 0, "done は exit 0: \(plain.stderr)")
    XCTAssertEqual(plain.stdout, "reply:hello\n", "stdout は message 本文のみ")
    XCTAssertTrue(plain.stderr.isEmpty, "成功時に stderr を汚さない: \(plain.stderr)")

    let result = try json(
      control.orb([
        "agent", "prompt", "\(tab)", "--text", "again", "--timeout-ms", "\(Self.waitTimeoutMs)",
        "--json",
      ]).stdout)
    XCTAssertEqual(result["state"] as? String, "done")
    XCTAssertEqual(result["message"] as? String, "reply:again")
    XCTAssertNotNil(result["seq"] as? Int, "seq は done イベントの seq")
  }

  func testPromptTakesStdinAndRequiresATabAndOneTextSource() throws {
    for args in [
      ["agent", "prompt", "--text", "x"], ["agent", "prompt", "1"],
      ["agent", "prompt", "1", "--text", "x", "--stdin"],
    ] {
      let outcome = ControlProcess.orbWithoutServer(
        args, env: ControlProcess.enclosingEnv(tab: "1"))
      XCTAssertEqual(
        outcome.status, 2, "`\(args.joined(separator: " "))` は usage エラー: \(outcome.stderr)")
    }

    let ready = try spawnReady()
    let (control, tab) = (ready.control, ready.tab)
    let outcome = control.orb(
      ["agent", "prompt", "\(tab)", "--stdin", "--timeout-ms", "\(Self.waitTimeoutMs)"],
      stdin: "from stdin")
    XCTAssertEqual(outcome.status, 0, "--stdin の本文で問える: \(outcome.stderr)")
    XCTAssertEqual(outcome.stdout, "reply:from stdin\n")
  }

  func testPromptExitsThreeWhenTheAgentAsksAndRefusesToPromptAWaitingAgent() throws {
    let ready = try spawnReady()
    let (control, tab) = (ready.control, ready.tab)

    let asked = control.orb(
      [
        "agent", "prompt", "\(tab)", "--text", "ask:continue?", "--timeout-ms",
        "\(Self.waitTimeoutMs)",
      ])
    XCTAssertEqual(asked.status, 3, "waiting は exit 3: \(asked.stdout)\(asked.stderr)")
    XCTAssertEqual(asked.stdout, "continue?\n", "stdout は質問文")

    let probe = "REFUSED_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let refused = control.orb(
      ["agent", "prompt", "\(tab)", "--text", probe, "--timeout-ms", "\(Self.waitTimeoutMs)"])
    XCTAssertEqual(refused.status, 1, "busy は RPC エラー（引数の問題ではない）: \(refused.stdout)")
    XCTAssertTrue(
      refused.stderr.contains("-32000") && refused.stderr.contains("agent busy (state: waiting")
        && refused.stderr.contains("send_key"),
      "拒否の理由と send_key への導線が残る: \(refused.stderr)")
    let listed = control.orbJSON(["tab", "list"])
    XCTAssertEqual(
      (listed["tabs"] as? [[String: Any]])?.first { $0["tabId"] as? Int == tab }?["agentState"]
        as? String, "waiting", "拒まれた prompt はエージェントを動かしていない")

    let seq = try XCTUnwrap(listed["seq"] as? Int, "seq の出所")
    let pressed = control.orb(["tab", "key", "\(tab)", "--key", "enter"])
    XCTAssertEqual(pressed.status, 0, "waiting への enter は送れる: \(pressed.stderr)")
    let woke = control.orb(
      [
        "wait", "\(tab)", "--kind", "agent_state", "--value", "done", "--after", "\(seq)",
        "--timeout-ms", "\(Self.waitTimeoutMs)",
      ])
    XCTAssertEqual(woke.status, 0, "enter の空行で偽 claude が done を報告する: \(woke.stderr)")
    XCTAssertFalse(
      control.orb(["tab", "text", "\(tab)", "--scrollback"]).stdout.contains(probe),
      "拒んだ text がタブに書かれている（waiting へ text＋Enter を打つと承認が確定する）")
  }

  func testPromptExitsFourWhenTheSessionEnds() throws {
    let ready = try spawnReady()
    let (control, tab) = (ready.control, ready.tab)

    let ended = control.orb(
      ["agent", "prompt", "\(tab)", "--text", "quit", "--timeout-ms", "\(Self.waitTimeoutMs)"])

    XCTAssertEqual(ended.status, 4, "clear は exit 4: \(ended.stdout)\(ended.stderr)")
    XCTAssertEqual(ended.stdout, "\n", "message が無ければ空")
  }

  func testPromptExitsFiveWhenTheTurnFails() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    _ = try stageFakeAgent(
      "codex",
      body: """
        notify() { printf '\\033]7501;state=%s:app=codex\\033\\\\' "$1"; }
        notify idle
        while IFS= read -r line; do
          notify working
          notify error
        done
        """)
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")
    let spawned = control.orbJSON(["agent", "spawn", "codex"])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int)
    let ready = control.orbJSON([
      "wait", "\(tab)", "--kind", "agent_state", "--value", "idle", "--after",
      "\(try XCTUnwrap(spawned["seq"] as? Int))", "--timeout-ms", "\(Self.waitTimeoutMs)",
    ])

    let failed = control.orb([
      "agent", "prompt", "\(tab)", "--text", "hello", "--timeout-ms", "\(Self.waitTimeoutMs)",
    ])

    XCTAssertEqual(failed.status, 5, "失敗したターンは exit 5: \(failed.stdout)\(failed.stderr)")
    XCTAssertEqual(failed.stdout, "ターンが失敗しました\n")
    let done = control.orbJSON([
      "wait", "\(tab)", "--kind", "agent_state", "--value", "done", "--after",
      "\(try XCTUnwrap(ready["seq"] as? Int))", "--timeout-ms", "\(Self.waitTimeoutMs)",
    ])
    XCTAssertEqual(
      (done["event"] as? [String: Any])?["failed"] as? Bool, true, "イベントにも失敗の印が付く")
  }

  func testPromptTimeoutExits124() throws {
    let ready = try spawnReady()
    let (control, tab) = (ready.control, ready.tab)

    let plain = control.orb([
      "agent", "prompt", "\(tab)", "--text", "slow:a", "--timeout-ms", "500",
    ])
    XCTAssertEqual(plain.status, 124, "時間切れは exit 124: \(plain.stdout)\(plain.stderr)")
    XCTAssertTrue(plain.stdout.isEmpty, "時間切れで stdout を汚さない: \(plain.stdout)")
    XCTAssertTrue(plain.stderr.contains("timed out"), "理由は stderr へ: \(plain.stderr)")
  }
}
