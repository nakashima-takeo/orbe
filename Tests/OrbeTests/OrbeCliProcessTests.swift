import Foundation
import OrbeSessionLog
import OrbeTestSupport
import XCTest

@testable import Orbe

final class OrbeCliProcessTests: OrbeTestCase {
  @discardableResult
  private func step(
    _ control: ControlProcess, _ args: [String], expect fragment: String,
    env: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line
  ) -> String {
    let label = "orb " + args.joined(separator: " ")
    let outcome = control.orb(args, env: env, file: file, line: line)
    XCTAssertEqual(
      outcome.status, 0, "\(label) が exit 0 でない: \(outcome.stderr)", file: file, line: line)
    XCTAssertTrue(
      outcome.stdout.contains(fragment),
      "\(label) の stdout に \"\(fragment)\" が無い: \(outcome.stdout)", file: file, line: line)
    return outcome.stdout
  }

  func failure(
    _ outcome: ControlProcess.Outcome, code: Int32, message: String, _ label: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      outcome.status, code,
      "\(label) は exit \(code): stdout=\(outcome.stdout) stderr=\(outcome.stderr)",
      file: file, line: line)
    XCTAssertTrue(
      outcome.stderr.contains(message),
      "\(label) の stderr に \"\(message)\" が無い: \(outcome.stderr)", file: file, line: line)
  }

  func workspaceRows(_ control: ControlProcess) throws -> [[String: Any]] {
    try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
  }

  func workspaceId(_ control: ControlProcess, active: Bool) throws -> String {
    try XCTUnwrap(
      workspaceRows(control).first(where: { $0["active"] as? Bool == active })?["id"] as? String,
      active ? "アクティブ WS が無い" : "背景 WS が無い")
  }

  func configValue(_ control: ControlProcess, _ key: String, args: [String] = []) -> Any? {
    control.orbJSON(["config", "get", key] + args)["value"]
  }

  private func driveWorkspaceSubcommands(_ control: ControlProcess) throws -> String {
    let before = try workspaceRows(control)
    let mainId = try XCTUnwrap(
      before.first(where: { $0["active"] as? Bool == true })?["id"] as? String,
      "ws list: アクティブ WS が無い"
    )

    let created = control.orbJSON(["ws", "new", "scratch", "--dir", "/tmp"])
    let scratchId = try XCTUnwrap(created["workspaceId"] as? String, "ws new: workspaceId を返さない")
    XCTAssertEqual(created["name"] as? String, "scratch", "ws new: 指定した名前で作られる")
    XCTAssertEqual(
      created["rootPath"] as? String, "/tmp", "ws new: --dir <path> が rootPath として効く")

    step(control, ["ws", "rename", "\(scratchId)", "renamed"], expect: "renamed workspace")
    let newRoot = TestScratch.caseDir.standardizedFileURL.appendingPathComponent("l4-root").path
    try FileManager.default.createDirectory(atPath: newRoot, withIntermediateDirectories: true)
    step(control, ["ws", "dir", "\(scratchId)", newRoot], expect: "set workspace")
    step(control, ["ws", "switch", "\(mainId)"], expect: "switched to workspace \(mainId)")

    let afterSwitch = try workspaceRows(control)
    XCTAssertEqual(
      afterSwitch.first(where: { $0["active"] as? Bool == true })?["id"] as? String, mainId,
      "ws switch: 指定した WS が実際にアクティブになる")
    XCTAssertEqual(
      afterSwitch.first(where: { $0["id"] as? String == scratchId })?["name"] as? String, "renamed",
      "ws rename: 改名が一覧に反映される")
    XCTAssertEqual(
      afterSwitch.first(where: { $0["id"] as? String == scratchId })?["rootPath"] as? String,
      newRoot, "ws dir: rootPath の変更が一覧に反映される")
    return scratchId
  }

  func testEverySubcommandDrivesOneLifecycle() throws {
    let control = try startControlProcess(workspaces: ["main"])

    let scratchId = try driveWorkspaceSubcommands(control)

    step(control, ["config", "list"], expect: "font-size")
    step(control, ["config", "set", "font-size", "17"], expect: "ok: font-size = 17 [global]")
    XCTAssertEqual(configValue(control, "font-size") as? Int, 17, "config get: set した値が読める")
    step(control, ["config", "unset", "font-size"], expect: "unset: font-size [global]")
    XCTAssertNotEqual(
      configValue(control, "font-size") as? Int, 17, "config unset: 明示値が外れて既定へ戻る")

    XCTAssertNotNil(
      control.orbJSON(["agent", "list"])["agents"] as? [[String: Any]],
      "agent list: agents を返さない（検出ゼロは空配列で成功）")

    let tabsBefore = try XCTUnwrap(
      control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]], "tab list: tabs を返さない")
    XCTAssertFalse(tabsBefore.isEmpty, "tab list: アクティブ WS のタブが 1 つも出ない")

    let opened = control.orbJSON(["tab", "new", "--dir", "/tmp"])
    let openedTab = try XCTUnwrap(opened["tabId"] as? Int, "tab new: tabId を返さない")
    let second = control.orbJSON(["tab", "new", "--dir", "/tmp"])
    let secondTab = try XCTUnwrap(second["tabId"] as? Int, "tab new: 2 枚目の tabId を返さない")

    XCTAssertNotNil(
      control.orbJSON(["tab", "text", "\(openedTab)"])["text"] as? String,
      "tab text: text を返さない")
    step(control, ["tab", "send", "\(openedTab)", "--text", "echo hi"], expect: "sent to tab")
    step(
      control, ["tab", "key", "\(openedTab)", "--key", "enter"],
      expect: "sent key enter to tab")

    step(control, ["tab", "focus", "\(openedTab)"], expect: "focused tab \(openedTab)")
    step(control, ["tab", "close", "\(secondTab)"], expect: "closed tab \(secondTab)")
    let openedTerminal = try XCTUnwrap(control.target.controlResolveTab(openedTab))
    control.target.controlReportAgent(
      tab: openedTerminal,
      report: AgentHookReport(agent: "claude", state: "idle", sessionId: "l4-sess-1"))
    step(
      control, ["tab", "close"], expect: "closed tab \(openedTab)",
      env: ControlProcess.enclosingEnv(tab: "\(openedTab)"))

    let tabsAfter = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    XCTAssertFalse(
      tabsAfter.contains { $0["tabId"] as? Int == openedTab || $0["tabId"] as? Int == secondTab },
      "tab close: 開いたタブが消える")

    try driveSessionSubcommands(control, sessionId: "l4-sess-1")

    step(control, ["ws", "rm", "\(scratchId)"], expect: "removed workspace \(scratchId)")
    XCTAssertFalse(
      try workspaceRows(control).contains { $0["id"] as? String == scratchId },
      "ws rm: 削除した WS が一覧から消える")
  }

  private func driveSessionSubcommands(_ control: ControlProcess, sessionId: String) throws {
    try driveSessionLog(control, sessionId: sessionId)
    try driveSessionClosedAndRestore(control, sessionId: sessionId)
  }

  private func sessionIds(_ result: [String: Any]) -> [String] {
    (result["events"] as? [[String: Any]] ?? []).compactMap {
      ($0["agent"] as? [String: Any])?["sessionId"] as? String
    }
  }

  private func driveSessionLog(_ control: ControlProcess, sessionId: String) throws {
    let log = try XCTUnwrap(control.orbJSON(["session", "log"])["events"] as? [[String: Any]])
    XCTAssertEqual(
      log.map { $0["event"] as? String }, ["opened", "closed"], "session log: opened → closed の 2 行"
    )
    XCTAssertEqual(
      log.last?["origin"] as? String, "controlAPI", "session log: tab close は controlAPI")
    let limited = control.orb(["session", "log", "--limit", "1", "--json"])
    XCTAssertEqual(limited.status, 0, limited.stderr)
    XCTAssertTrue(
      limited.stderr.contains("truncated"),
      "session log --limit: 落とした側を stderr で告げる: \(limited.stderr)")
    let limitedJSON = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(limited.stdout.utf8)) as? [String: Any])
    XCTAssertEqual(
      (limitedJSON["events"] as? [[String: Any]])?.map { $0["event"] as? String }, ["closed"],
      "session log --limit 1: 新しい側の 1 件")
    XCTAssertEqual(limitedJSON["truncated"] as? Bool, true)

    let oldId = "l4-old-1"
    try SessionLogWriter.append(
      SessionEvent(
        ts: Date().addingTimeInterval(-90 * 60), kind: .opened,
        workspace: .init(name: "main", rootPath: "/tmp"), cwd: "/tmp/a\tb\u{202E}c\u{2066}d 🧑‍💻",
        agent: try XCTUnwrap(SessionEvent.Agent(command: "claude", sessionId: oldId))),
      to: XCTUnwrap(AgentSessionLog.fileURL))
    let recent = step(control, ["session", "log", "--since", "30m"], expect: sessionId)
    let columns = recent.split(separator: "\n").map {
      $0.split(separator: "\t", omittingEmptySubsequences: false)
    }
    XCTAssertEqual(columns.map(\.count), [8, 8], "session log: 人向けの行は 8 列: \(recent)")
    XCTAssertEqual(
      columns.map { $0[6] == "-" }, [true, false], "session log: title 列は closed にだけ載る")
    XCTAssertEqual(columns.last?[7], "controlAPI", "session log: 人向けの行に origin が載る: \(recent)")
    XCTAssertFalse(recent.contains(oldId), "session log --since 30m: 90 分前の行は落ちる: \(recent)")
    for since in ["2h", "1d"] {
      let old = step(control, ["session", "log", "--since", since], expect: oldId)
        .split(separator: "\n").first { $0.contains(oldId) }?
        .split(separator: "\t", omittingEmptySubsequences: false)
      XCTAssertEqual(
        old?[5], "/tmp/a b c d 🧑‍💻",
        "session log: タブ文字と双方向制御文字は空白になり、ZWJ でつないだ絵文字は残る")
    }
    let hourAgo = SessionEvent.iso8601(Date().addingTimeInterval(-3600))
    XCTAssertEqual(
      sessionIds(control.orbJSON(["session", "log", "--until", hourAgo])), [oldId],
      "session log --until: 1 時間前までは 90 分前の 1 行だけ")
    XCTAssertEqual(
      sessionIds(control.orbJSON(["session", "log", "--session", "nope"])), [],
      "session log --session: 一致しない id は空")
  }

  private func driveSessionClosedAndRestore(_ control: ControlProcess, sessionId: String) throws {
    let second = "l4-sess-2"
    let opened = try XCTUnwrap(control.target.openTab(workspaceIndex: 0, cwd: "/tmp"))
    let tab = try XCTUnwrap(control.target.controlResolveTab(opened.tabId))
    tab.terminalBody!.applyReport(
      AgentHookReport(agent: "claude", state: "idle", sessionId: second))
    control.target.closeTab(tab, origin: .gesture)

    let human = step(control, ["session", "closed"], expect: "1 session closed (gesture)")
    XCTAssertTrue(
      human.contains("1 session closed (controlAPI)"), "session closed: 群ごとの見出し: \(human)")
    XCTAssertTrue(
      human.contains("\tclaude\t\(second)\tmain\t"), "session closed: メンバー行: \(human)")
    let groups = try XCTUnwrap(
      control.orbJSON(["session", "closed"])["groups"] as? [[String: Any]],
      "session closed: groups を返さない")
    XCTAssertEqual(
      groups.map { $0["origin"] as? String }, ["gesture", "controlAPI"], "session closed: 新しい順")
    let at = try XCTUnwrap(groups.last?["at"] as? String, "session closed: 群の at")
    let sessions = try XCTUnwrap(groups.last?["sessions"] as? [[String: Any]])
    XCTAssertEqual((sessions.first?["agent"] as? [String: Any])?["sessionId"] as? String, sessionId)

    step(control, ["session", "restore", second], expect: "\(second)\trestored")
    step(control, ["session", "restore", "--at", at], expect: "\(sessionId)\trestored")

    let wholeId = "l4-old-2"
    let wholeSecond = Date(
      timeIntervalSince1970: (Date().timeIntervalSince1970 - 80 * 60).rounded(.down))
    for kind in [SessionEvent.Kind.opened, .closed(origin: .process, reason: nil, title: nil)] {
      control.target.sessionLog.record(
        SessionEvent(
          ts: wholeSecond, kind: kind, workspace: .init(name: "main", rootPath: "/tmp"),
          cwd: "/tmp",
          agent: try XCTUnwrap(SessionEvent.Agent(command: "claude", sessionId: wholeId))))
    }
    let wholeISO = SessionEvent.iso8601(wholeSecond)
    XCTAssertTrue(wholeISO.hasSuffix(".000Z"), "前提: 秒ちょうどの at")
    step(
      control, ["session", "restore", "--at", String(wholeISO.dropLast(5)) + "Z"],
      expect: "\(wholeId)\trestored")
    let restoredTabs = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    for id in [sessionId, second, wholeId] {
      XCTAssertTrue(
        restoredTabs.contains { $0["agentSessionId"] as? String == id },
        "session restore: 休眠チケット \(id) が tab list に agentSessionId 付きで現れる")
    }
    let again = control.orbJSON(["session", "restore", sessionId, second])
    XCTAssertEqual(
      (again["results"] as? [[String: Any]])?.map { $0["status"] as? String },
      ["already-present", "already-present"], "session restore --json: 再実行は already-present")
    XCTAssertTrue(
      try XCTUnwrap(control.orbJSON(["session", "closed"])["groups"] as? [[String: Any]]).isEmpty,
      "session closed: 戻ったものは消える")
    let unknown = control.orb(["session", "restore", "nope-1"])
    XCTAssertEqual(unknown.status, 1, "session restore: 未知 id は exit 1: \(unknown.stderr)")
    XCTAssertTrue(unknown.stdout.contains("nope-1\tunknown"), unknown.stdout)
  }

  func testBareOrbResolvesToBundledCliInsideTab() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(control.target.current.tabs.first, "タブが無い")
    let surface = tab.surface!
    XCTAssertEqual(control.target.current.tabs.count, 1, "前提: 1 タブ")

    var env = ["PATH": "/usr/bin:/bin"]
    OrbeRuntimeEnv.inject(into: &env, tabId: tab.id)
    let resolved = ControlProcess.run(
      URL(fileURLWithPath: "/bin/sh"), ["-c", "command -v orb"], env: env)
    let bundled = try XCTUnwrap(BundledResources.root, "同梱物がステージされていない")
      .appendingPathComponent("bin/orb").path
    XCTAssertEqual(
      resolved.stdout.trimmingCharacters(in: .whitespacesAndNewlines), bundled,
      "タブの PATH 先頭が同梱 orb へ解決しない（前置が外れると別インスタンスの orb に落ちる）")

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        !(surface.controlReadText(scrollback: false) ?? "")
          .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }, "シェルのプロンプトが描かれない（この後の入力は捨てられうる）")

    surface.pasteText("echo \"$0\"; orb tab new")
    surface.controlSendKey(try XCTUnwrap(ControlKey.parse("enter")))

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) { control.target.current.tabs.count == 2 },
      "bare `orb` がタブ内で解決していない: \(surface.controlReadText(scrollback: true) ?? "")")

    if getppid() != 1 {
      XCTAssertTrue(
        waitUntil(ControlProcess.tabSettleTimeout) {
          (surface.controlReadText(scrollback: true) ?? "").contains("/bin/dash")
        }, "シェルを指定しないタブが、隔離ハーネスの決めたシェルで起動していない（開発者のシェルの設定が読まれる）")
    }
  }
}
