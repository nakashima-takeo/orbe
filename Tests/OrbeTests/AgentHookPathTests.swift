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

  @discardableResult
  private func runShim(
    _ shim: URL, agent: String = "claude", env: [String: String], state: String, stdin: String,
    detached: Bool = false, file: StaticString = #filePath, line: UInt = #line
  ) -> TimeInterval {
    let started = Date()
    let sh = URL(fileURLWithPath: "/bin/sh")
    let args = [shim.path, agent, state]
    let outcome =
      detached
      ? ControlProcess.runDetached(
        sh, args, env: env, stdin: stdin, child: .newSession, file: file, line: line)
      : ControlProcess.run(sh, args, env: env, stdin: stdin, file: file, line: line)
    XCTAssertEqual(
      outcome.status, 0, "シムは常に exit 0（hook を落とさない）: \(outcome.stderr)", file: file, line: line)
    return Date().timeIntervalSince(started)
  }

  private func tabEnv(_ tab: WorkspaceTab) -> [String: String] {
    var env = ["PATH": "/usr/bin:/bin"]
    OrbeRuntimeEnv.inject(into: &env, tabId: tab.id)
    return env
  }

  private func firstTab(_ control: ControlProcess) throws -> WorkspaceTab {
    try XCTUnwrap(control.target.current.tabs.first, "タブが無い")
  }

  func testInjectedEnvCarriesHookReportToItsOwnTab() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let shim = try stagePlugin()
    let tab = try firstTab(control)
    let env = tabEnv(tab)

    XCTAssertEqual(env["ORBE_TAB"], String(tab.id), "自タブ id が報告元として注入される")
    XCTAssertEqual(env["ORBE_SOCK"], ControlServer.shared.socketPath, "自インスタンスの socket が注入される")
    XCTAssertEqual(
      env["ORBE_REPORT_BIN"], BundledResources.root?.appendingPathComponent("bin/orbe-report").path,
      "同梱 orbe-report の絶対パスが注入される")
    XCTAssertEqual(
      env["ORBE_BUNDLE_ID"], "dev.orbe.app.dev",
      "常用の Orbe Dev がプラグインに刻んだチャネルを、プロセスの bundle ID によらず名乗る")

    let took = runShim(
      shim, env: env, state: "waiting", stdin: #"{"session_id":"s-1","message":"許可しますか"}"#)

    XCTAssertEqual(
      tab.agentState, "waiting",
      "hook の報告が、シムが返った時点でタブ \(tab.id) に届いていない（シムは \(took) 秒で返った）。"
        + "これが待たずに成り立たなくなれば、testHookOutsideOrbeTabLeavesTabStateUntouched の確かめる時点も成り立たない")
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
      let tabId = try control.target.controlSpawn(
        workspaceId: nil, cwd: nil, command: "/bin/sh \(ShellWord.quoted(script.path))",
        openedByJob: false
      ).get()
      let tab = try XCTUnwrap(control.target.controlResolveTab(tabId))

      XCTAssertTrue(
        waitUntil(ControlProcess.tabSettleTimeout) { tab.agentState == "working" },
        "\(shape): タブ上の codex が実行した hook の報告がそのタブに届かない（agentState=\(tab.agentState ?? "nil")）")
      XCTAssertEqual(
        tab.terminalBody!.agentSlot.session,
        AgentSession(command: "codex", sessionId: "s-\(index)"), shape)
    }
  }

  func testCodexHookFromADetachedProcessReportsNothingEvenWithTheTabsEnv() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let codexShim = try stageCodexPlugin()
    let shim = try stagePlugin()
    let tab = try firstTab(control)
    let env = tabEnv(tab)

    runShim(codexShim, agent: "codex", env: env, state: "working", stdin: "{}", detached: true)
    XCTAssertNil(tab.agentState, "切り離した codex の hook でタブ状態が動いた")

    let took = runShim(
      shim, agent: "claude", env: env, state: "working", stdin: "{}", detached: true)
    XCTAssertEqual(
      tab.agentState, "working",
      "切り離した claude の hook の報告が、シムが返った時点で届いていない（シムは \(took) 秒で返った）")
  }

  func testHookOutsideOrbeTabLeavesTabStateUntouched() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let shim = try stagePlugin()
    let tab = try firstTab(control)
    let env = tabEnv(tab)

    for dropped in ["ORBE_TAB", "ORBE_SOCK"] {
      var partial = env
      partial.removeValue(forKey: dropped)
      runShim(shim, env: partial, state: "working", stdin: "{}")
      XCTAssertNil(tab.agentState, "\(dropped) が無い呼び出しでタブ状態が動いた")
    }
  }
}
