import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentHookPathTests: OrbeTestCase {
  private func stagePlugin() throws -> URL {
    try ControlProcess.stagePlugin().appendingPathComponent("hooks/orbe-agent-status.sh")
  }

  private func stageCodexPlugin() throws -> URL {
    try ControlProcess.stageCodexPlugin().appendingPathComponent("hooks/orbe-agent-status.sh")
  }

  private func runShim(
    _ shim: URL, agent: String = "claude", env: [String: String], state: String, stdin: String,
    detached: Bool = false, file: StaticString = #filePath, line: UInt = #line
  ) {
    let sh = URL(fileURLWithPath: "/bin/sh")
    let args = [shim.path, agent, state]
    let outcome =
      detached
      ? ControlProcess.runDetached(
        sh, args, env: env, stdin: stdin, child: .newSession, file: file, line: line)
      : ControlProcess.run(sh, args, env: env, stdin: stdin, file: file, line: line)
    XCTAssertEqual(
      outcome.status, 0, "シムは常に exit 0（hook を落とさない）: \(outcome.stderr)", file: file, line: line)
  }

  private func tabEnv(_ tab: WorkspaceTab) -> [String: String] {
    var env = ["PATH": "/usr/bin:/bin"]
    OrbeRuntimeEnv.inject(into: &env, tabId: tab.id)
    return env
  }

  private func runningTab(_ control: ControlProcess) throws -> WorkspaceTab {
    let tab = try XCTUnwrap(control.target.current.tabs.first, "タブが無い")
    let terminal = try XCTUnwrap(tab.terminalBody?.terminal as? HostTerminal)
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) { terminal.hasRunningShell }, "前提: シェルが動いている")
    return tab
  }

  private func recordStates(of tab: WorkspaceTab) -> () -> [String?] {
    var states: [String?] = []
    let onEvent = tab.onEvent
    tab.onEvent = { [unowned tab] event in
      if case .agentChanged = event { states.append(tab.agentState) }
      onEvent?(event)
    }
    return { states }
  }

  func testInjectedEnvCarriesHookReportToItsOwnTab() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let shim = try stagePlugin()
    let tab = try runningTab(control)
    let env = tabEnv(tab)

    XCTAssertEqual(env["ORBE_TAB"], String(tab.id), "自タブ id が報告元として注入される")
    XCTAssertEqual(env["ORBE_SOCK"], ControlServer.shared.socketPath, "自インスタンスの socket が注入される")
    XCTAssertEqual(
      env["ORBE_REPORT_BIN"], BundledResources.root?.appendingPathComponent("bin/orbe-report").path,
      "同梱 orbe-report の絶対パスが注入される")
    XCTAssertEqual(
      env["ORBE_BUNDLE_ID"], "dev.orbe.app.dev",
      "常用の Orbe Dev がプラグインに刻んだチャネルを、プロセスの bundle ID によらず名乗る")

    runShim(shim, env: env, state: "waiting", stdin: #"{"session_id":"s-1","message":"許可しますか"}"#)

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) { tab.agentState == "waiting" },
      "hook の報告がタブ \(tab.id) に届かない（agentState=\(tab.agentState ?? "nil")）")
    XCTAssertEqual(
      tab.terminalBody!.agentSlot.session?.sessionId, "s-1",
      "stdin の session_id が resume 鍵としてタブまで届く")
  }

  func testCodexHookFromTheTabsTerminalReportsToItsOwnTabWhateverTheShellDoesWithIt() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let shim = try stageCodexPlugin()
    let hook = ["/bin/sh", shim.path, "codex", "working"]
    let command = hook.map(ShellWord.quoted).joined(separator: " ")
    let shapes = [
      ("間のシェルが exec する", hook),
      ("間のシェルが exec しない", ["/bin/sh", "-c", command + "; :"]),
      ("間のシェルが hook を別のプロセスグループへ移す", ["/bin/sh", "-c", "set -m; " + command + "; :"]),
    ]
    for (index, (shape, words)) in shapes.enumerated() {
      let script = TestScratch.caseDir.appendingPathComponent("codex-hook-\(index).sh")
      try Data(
        """
        printf '%s' '{"session_id":"s-\(index)"}' | \(ControlProcess.shellCommand(words, as: .newSession))
        exec /bin/sleep 600
        """.utf8
      ).write(to: script)
      let tabId = try control.target.session.controlSpawn(
        workspaceId: nil, cwd: nil, command: "/bin/sh \(ShellWord.quoted(script.path))",
        openedByJob: false
      ).get()
      let tab = try XCTUnwrap(control.target.session.controlResolveTab(tabId))

      XCTAssertTrue(
        waitUntil(ControlProcess.tabSettleTimeout) { tab.agentState == "working" },
        "\(shape): タブ上の codex が実行した hook の報告がそのタブに届かない（agentState=\(tab.agentState ?? "nil")）")
      XCTAssertEqual(
        tab.terminalBody!.agentSlot.session,
        AgentSession(command: "codex", sessionId: "s-\(index)"), shape)
    }
  }

  func testNonInteractiveCLIsInATabLeaveItsConversationUntouched() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let shims = ["codex": try stageCodexPlugin(), "claude": try stagePlugin()]
    func report(_ agent: String, _ state: String) throws -> String {
      let hook = ["/bin/sh", try XCTUnwrap(shims[agent]).path, agent, state]
      return "printf '{}' | " + ControlProcess.shellCommand(hook, as: .newSession)
    }
    let directory = TestScratch.caseDir
    try Data(try report("codex", "done").utf8).write(to: directory.appendingPathComponent("exec"))
    let script = directory.appendingPathComponent("conversations.sh")
    try Data(
      """
      \(try report("codex", "working"))
      (cd \(ShellWord.quoted(directory.path)) && /bin/sh exec)
      export CLAUDE_CODE_ENTRYPOINT=sdk-cli CLAUDE_CODE_SESSION_ATTENDED=0
      \(try report("claude", "idle"))
      export CLAUDE_CODE_SESSION_ATTENDED=1
      \(try report("claude", "waiting"))
      exec /bin/sleep 600
      """.utf8
    ).write(to: script)

    let tabId = try control.target.session.controlSpawn(
      workspaceId: nil, cwd: nil, command: "/bin/sh \(ShellWord.quoted(script.path))",
      openedByJob: false
    ).get()
    let tab = try XCTUnwrap(control.target.session.controlResolveTab(tabId))
    let states = recordStates(of: tab)

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) { tab.agentState == "waiting" },
      "対話の claude の報告が届かない（agentState=\(tab.agentState ?? "nil")）")
    XCTAssertEqual(
      states(), ["working", "waiting"],
      "対話の codex と claude の報告だけが届く（done は codex exec、idle は claude -p の報告）")
  }

  func testCodexHookFromADetachedProcessReportsNothingEvenWithTheTabsEnv() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let codexShim = try stageCodexPlugin()
    let shim = try stagePlugin()
    let tab = try runningTab(control)
    let env = tabEnv(tab)
    let states = recordStates(of: tab)

    runShim(codexShim, agent: "codex", env: env, state: "done", stdin: "{}", detached: true)
    runShim(shim, agent: "claude", env: env, state: "working", stdin: "{}", detached: true)

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) { tab.agentState == "working" },
      "切り離した claude の hook の報告が届かない（agentState=\(tab.agentState ?? "nil")）")
    XCTAssertEqual(states(), ["working"], "切り離した codex の hook でタブ状態が動いた")
  }

  func testHookOutsideOrbeTabLeavesTabStateUntouched() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let shim = try stagePlugin()
    let tab = try runningTab(control)
    let env = tabEnv(tab)

    let states = recordStates(of: tab)

    for dropped in ["ORBE_TAB", "ORBE_SOCK"] {
      var partial = env
      partial.removeValue(forKey: dropped)
      runShim(shim, env: partial, state: "waiting", stdin: "{}")
    }
    runShim(shim, env: env, state: "working", stdin: "{}")

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) { tab.agentState == "working" },
      "前提: 変数がそろった呼び出しは届く")
    XCTAssertEqual(states(), ["working"], "変数が欠けた呼び出しでタブ状態が動いた")
  }
}
