import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class OrbeCliAgentProcessTests: OrbeTestCase {
  func testAgentListReportsDetectedAgentWithResolvedPath() throws {
    let fake = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let agents = try XCTUnwrap(
      control.orbJSON(["agent", "list"])["agents"] as? [[String: Any]], "agent list: agents を返さない")
    let codex = try XCTUnwrap(
      agents.first { $0["command"] as? String == "codex" }, "仕込んだ codex が出ない: \(agents)")
    XCTAssertEqual(codex["path"] as? String, fake.path, "path は解決済みの絶対パス")

    let plain = control.orb(["agent", "list"])
    XCTAssertEqual(plain.status, 0, "agent list は exit 0: \(plain.stderr)")
    XCTAssertTrue(
      plain.stdout.contains("codex\t\(fake.path)"), "人間向けは command\\tpath: \(plain.stdout)")
  }

  func testAgentSpawnLaunchesTheAgentInANewTab() throws {
    let fake = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let tabsBefore = Set(
      try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
        .compactMap { $0["tabId"] as? Int })

    let spawned = control.orbJSON(["agent", "spawn", "codex"])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int, "spawn_agent が tabId を返さない")
    XCTAssertFalse(tabsBefore.contains(tab), "既存タブを使い回さず新タブに生える")
    let workspaceId = try XCTUnwrap(
      spawned["workspaceId"] as? String, "spawn_agent は workspaceId も返す")
    let agent = try XCTUnwrap(spawned["agent"] as? [String: Any], "spawn_agent は agent を返す")
    XCTAssertEqual(agent["command"] as? String, "codex")
    XCTAssertEqual(agent["path"] as? String, fake.path, "起動に使うのは解決済み絶対パス")
    XCTAssertNil(spawned["sessionId"], "渡した sessionId を反響しない")
    XCTAssertEqual(spawned["ready"] as? Bool, false, "codex は idle を報告できないので待たず ready:false")
    XCTAssertNil(spawned["agentSessionId"], "ready:false に agentSessionId は無い")

    waitForTabText(control, tab: tab, contains: fake.marker)

    let tabs = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    XCTAssertEqual(
      tabs.first { $0["tabId"] as? Int == tab }?["workspaceId"] as? String, workspaceId,
      "返った workspaceId は実際の所属 workspace")
  }

  func testAgentSpawnWithoutArgumentResolvesTheTargetWorkspaceNotTheActiveOne() throws {
    _ = try stageFakeAgent("agy")
    let codex = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main", "background"])
    waitForDetection(control, "agy")
    waitForDetection(control, "codex")

    let list = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    let activeId = try XCTUnwrap(
      list.first(where: { $0["active"] as? Bool == true })?["id"] as? String, "アクティブ WS が無い")
    let backgroundId = try XCTUnwrap(
      list.first(where: { $0["active"] as? Bool == false })?["id"] as? String, "背景 WS が無い")
    for (id, agent) in [(activeId, "agy"), (backgroundId, "codex")] {
      let written = control.orb(
        ["config", "set", "default-agent", agent, "--workspace", "\(id)"])
      XCTAssertEqual(written.status, 0, "default-agent を WS \(id) へ書けない: \(written.stderr)")
    }

    let inActive = control.orbJSON(["agent", "spawn"])
    XCTAssertEqual(
      (inActive["agent"] as? [String: Any])?["command"] as? String, "agy",
      "--workspace なしはアクティブ WS の default-agent で解く")

    let spawned = control.orbJSON(["agent", "spawn", "--workspace", "\(backgroundId)"])
    XCTAssertEqual(
      (spawned["agent"] as? [String: Any])?["command"] as? String, "codex",
      "アクティブ WS の default-agent（agy）ではなく対象 WS の設定で解く")
    waitForTabText(
      control, tab: try XCTUnwrap(spawned["tabId"] as? Int), contains: codex.marker)
  }

  func testAgentSpawnIntoBackgroundWorkspaceKeepsTheForegroundAndStaysUsable() throws {
    let fake = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main", "background"])
    waitForDetection(control, "codex")

    let before = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    let activeId = try XCTUnwrap(
      before.first(where: { $0["active"] as? Bool == true })?["id"] as? String, "アクティブ WS が無い")
    let backgroundId = try XCTUnwrap(
      before.first(where: { $0["active"] as? Bool == false })?["id"] as? String, "背景 WS が無い")

    let spawned = control.orbJSON(
      ["agent", "spawn", "codex", "--workspace", "\(backgroundId)"])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int, "背景 WS への spawn が tabId を返さない")
    XCTAssertEqual(
      spawned["workspaceId"] as? String, backgroundId, "指定した背景 WS に生える")

    let after = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    XCTAssertEqual(
      after.first(where: { $0["active"] as? Bool == true })?["id"] as? String, activeId,
      "背景 WS への spawn がアクティブ WS を奪っている（前面化しないのが契約）")
    let background = try XCTUnwrap(after.first { $0["id"] as? String == backgroundId })
    XCTAssertEqual(background["active"] as? Bool, false, "背景のまま")
    XCTAssertEqual(
      background["activated"] as? Bool, true,
      "新規タブの off-screen materialize は workspace の現在状態に反映する")

    waitForTabText(control, tab: tab, contains: fake.marker)

    let probe = "PING_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let sent = control.orb(["tab", "send", "\(tab)", "--text", probe])
    XCTAssertEqual(sent.status, 0, "背景タブへの send_text が失敗した: \(sent.stderr)")
    waitForTabText(control, tab: tab, contains: probe)
    let pressed = control.orb(["tab", "key", "\(tab)", "--key", "enter"])
    XCTAssertEqual(pressed.status, 0, "背景タブへの send_key が失敗した: \(pressed.stderr)")
    waitForTabText(control, tab: tab, contains: probe, times: 2)

    let surface = try XCTUnwrap(
      control.target.controlResolveTab(tab)?.surface, "返った tabId がタブに解決できない")
    let foreground = try XCTUnwrap(
      control.target.current.tabs.first?.surface?.bounds.size, "前面 WS にタブが無い")
    XCTAssertGreaterThan(foreground.width, 0, "前提: 前面の端末面が実サイズを持つ")
    XCTAssertEqual(
      surface.bounds.size, foreground,
      "背景 WS のタブが前面の端末面と同じ実サイズで起きていない（pty が libghostty 既定サイズのまま残る）")
  }

  func testAgentSpawnRejectsBothTextSources() {
    let outcome = ControlProcess.orbWithoutServer([
      "agent", "spawn", "codex", "--text", "x", "--stdin",
    ])
    XCTAssertEqual(outcome.status, 2, outcome.stderr)
    XCTAssertTrue(outcome.stderr.contains("pass only one of --text / --stdin"), outcome.stderr)
  }

  func testAgentSpawnPassesThePromptAsTheFirstInputOfTheConversation() throws {
    let codex = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let viaOrb = control.orb(["agent", "spawn", "codex", "--stdin", "--json"], stdin: "-x hi")
    XCTAssertEqual(viaOrb.status, 0, "agent spawn --stdin が失敗した: \(viaOrb.stderr)")
    let orbTab = try XCTUnwrap(
      (try JSONSerialization.jsonObject(with: Data(viaOrb.stdout.utf8)) as? [String: Any])?[
        "tabId"] as? Int)
    let orbText = waitForTabText(control, tab: orbTab, contains: codex.marker)
    XCTAssertTrue(
      orbText.contains("\(codex.marker) --no-daemon -- -x hi"),
      "codex の最初の入力が末尾の -- の後に置かれていない: \(orbText)")

    let empty = control.mcpJSON("spawn_agent", ["command": "codex", "prompt": ""])
    let emptyText = waitForTabText(
      control, tab: try XCTUnwrap(empty["tabId"] as? Int), contains: codex.marker)
    XCTAssertFalse(
      emptyText.contains("\(codex.marker) --no-daemon --"),
      "空文字の prompt で入力の席が組まれている: \(emptyText)")
  }

  func testAgentSpawnAndResumeLaunchInTheGivenDirectory() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("launch-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "LAUNCHED_HERE\n".write(
      to: dir.appendingPathComponent("here"), atomically: true, encoding: .utf8)
    let fake = try stageFakeAgent("codex", body: "cat here; exec /bin/cat")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")
    func launch(_ args: [String]) throws -> Int {
      let launched = control.orbJSON(
        ["agent"] + args + ["--dir", "launch-dir"], cwd: TestScratch.caseDir.path)
      XCTAssertEqual((launched["agent"] as? [String: Any])?["command"] as? String, "codex")
      XCTAssertNil(launched["sessionId"], "渡した sessionId を反響しない")
      return try XCTUnwrap(launched["tabId"] as? Int, "\(args) が tabId を返さない")
    }

    waitForTabText(control, tab: try launch(["spawn", "codex"]), contains: "LAUNCHED_HERE")

    let sessionId = UUID().uuidString
    let resumed = try launch(["resume", "codex", sessionId])
    let text = waitForTabText(control, tab: resumed, contains: fake.marker)
    XCTAssertTrue(
      text.contains("resume \(sessionId)"),
      "resume の引数が agent へ渡っていない（素の起動に化けている）: \(text)")
    waitForTabText(control, tab: resumed, contains: "LAUNCHED_HERE")
  }

  func testAgentResumeOfAConversationAlreadyOpenReturnsItsTab() throws {
    _ = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")
    let sessionId = UUID().uuidString
    let first = try XCTUnwrap(
      control.orbJSON(["agent", "resume", "codex", sessionId])["tabId"] as? Int)
    let tabs = control.target.workspaces.flatMap(\.tabs).count

    let again = control.orbJSON(["agent", "resume", "codex", sessionId])

    XCTAssertEqual(again["tabId"] as? Int, first, "開いている会話のタブを返す")
    XCTAssertEqual(control.target.workspaces.flatMap(\.tabs).count, tabs, "新しく起こさない")
  }

  func testAgentLaunchRejectionsComeFromControl() throws {
    _ = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let unknown = control.orb(["agent", "spawn", "nosuch"])
    XCTAssertEqual(unknown.status, 1, "未検出 agent は RPC エラー: \(unknown.stdout)\(unknown.stderr)")
    XCTAssertTrue(
      unknown.stderr.contains("-32602") && unknown.stderr.contains("agent not detected"),
      "未検出 agent の理由が残る: \(unknown.stderr)")

    let injected = control.orb(["agent", "resume", "codex", "a;rm -rf /"])
    XCTAssertEqual(injected.status, 1, "不正 session ID は RPC エラー")
    XCTAssertTrue(
      injected.stderr.contains("-32602") && injected.stderr.contains("invalid sessionId"),
      "不正 session ID の理由が残る: \(injected.stderr)")

    let stray = control.orb(["agent", "spawn", "codex", "--workspace", UUID().uuidString])
    XCTAssertEqual(stray.status, 1, "未知 workspaceId は RPC エラー")
    XCTAssertTrue(
      stray.stderr.contains("-32004") && stray.stderr.contains("workspace not found"),
      "未知 workspaceId はアクティブへ逸れず落ちる: \(stray.stderr)")
  }
}
