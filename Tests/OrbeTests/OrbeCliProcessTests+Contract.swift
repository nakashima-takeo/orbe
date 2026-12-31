import Foundation
import OrbePaths
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension OrbeCliProcessTests {
  private func write(
    _ control: ControlProcess, _ args: [String], _ label: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let outcome = control.orb(args, file: file, line: line)
    XCTAssertEqual(
      outcome.status, 0, "\(label) への書き込みが失敗した: \(outcome.stderr)", file: file, line: line)
  }

  private func json(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws
    -> [String: Any]
  {
    let data = try XCTUnwrap(text.data(using: .utf8), file: file, line: line)
    return try XCTUnwrap(
      try JSONSerialization.jsonObject(with: data) as? [String: Any],
      "JSON オブジェクトとして読めない: \(text)", file: file, line: line)
  }

  func usageError(_ args: [String], env: [String: String] = [:]) -> String {
    let outcome = ControlProcess.orbWithoutServer(args, env: env)
    XCTAssertEqual(outcome.status, 2, "\(args) \(outcome.stderr)")
    XCTAssertEqual(outcome.stdout, "", "\(args)")
    return outcome.stderr
  }

  func testUsageErrorsAreRejectedBeforeTouchingTheSocket() {
    failure(
      ControlProcess.orbWithoutServer(["config", "get"]), code: 2,
      message: "config get requires <key>", "引数不足")
    failure(
      ControlProcess.orbWithoutServer(["tab", "close", "abc"]), code: 2,
      message: "invalid tab id: abc", "非数値 id")
    failure(
      ControlProcess.orbWithoutServer(["tab", "close"], env: ControlProcess.enclosingEnv()),
      code: 2,
      message: "no tab in context", "ORBE_TAB 無しの tab 対象欠如")
    failure(
      ControlProcess.orbWithoutServer(["tab", "key", "5"]), code: 2,
      message: "tab key requires --key <key>", "--key 自体の欠如")
    failure(
      ControlProcess.orbWithoutServer(["agent", "resume", "codex"]), code: 2,
      message: "agent resume requires <agent> and <session-id>", "resume の引数不足")
    failure(
      ControlProcess.orbWithoutServer(["session", "log", "--since", "yesterday"]), code: 2,
      message: "--since requires an ISO 8601 time", "解けない --since")
    failure(
      ControlProcess.orbWithoutServer(["session", "log", "--since", "1h30m"]), code: 2,
      message: "--since requires an ISO 8601 time", "複合の相対指定")
    failure(
      ControlProcess.orbWithoutServer(["session", "restore"]), code: 2,
      message: "session restore requires <session-id>... or --at <iso>", "restore の対象欠如")
    failure(
      ControlProcess.orbWithoutServer(["session", "restore", "s-1", "--at", "2026-01-01T00:00:00Z"]
      ),
      code: 2, message: "not both", "id と --at の併用")
  }

  func testRequiredArgumentsAreCheckedBeforeResolvingTheCurrentWorkspace() {
    for (args, message) in [
      (["config", "get"], "config get requires <key>"),
      (["config", "set", "font-size"], "config set requires <key> <value>"),
      (["config", "unset"], "config unset requires <key>"),
      (["agent", "spawn", "--text", "x", "--stdin"], "pass only one of --text / --stdin"),
      (["agent", "resume", "codex"], "agent resume requires <agent> and <session-id>"),
    ] {
      let command = args + ["--workspace", "current"]
      XCTAssertEqual(usageError(command), "error: \(message)\n", "\(command)")
    }
  }

  func testUnreachableSocketExitsOneWithStructuredMessage() throws {
    let missing = TestScratch.caseDir.appendingPathComponent("no-orbe-here").path
    for args in [["ws", "list"], ["wait"]] {
      let plain = ControlProcess.orbWithoutServer(args, env: [OrbePaths.stateDirEnvVar: missing])
      failure(plain, code: 1, message: "Orbe not running (cannot connect", "\(args)")
      XCTAssertEqual(plain.stdout, "", "\(args)")
    }

    let structured = ControlProcess.orbWithoutServer(
      ["ws", "list", "--json"], env: [OrbePaths.stateDirEnvVar: missing])
    XCTAssertEqual(structured.status, 1, "--json でも終了コードは 1")
    let error = try XCTUnwrap(
      try json(structured.stdout)["error"] as? [String: Any], "--json は error を stdout へ載せる")
    XCTAssertEqual(error["code"] as? Int, -1, "接続エラーの code は -1（RPC の code と衝突しない）")
    XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
  }

  func testJsonFlagRoutesOutputToStdoutAndIsPositionIndependent() throws {
    let control = try startControlProcess()

    let ok = control.orb(["ws", "list", "--json"])
    XCTAssertEqual(ok.status, 0, "read の成功は exit 0")
    XCTAssertNotNil(try json(ok.stdout)["workspaces"], "成功時の生 JSON は stdout へ")
    XCTAssertTrue(ok.stderr.isEmpty, "成功時に stderr へは何も出さない: \(ok.stderr)")

    let plain = control.orb(["ws", "switch", UUID().uuidString])
    failure(plain, code: 1, message: "error -32004", "RPC エラー")
    XCTAssertTrue(plain.stdout.isEmpty, "非 --json のエラーは stdout を汚さない: \(plain.stdout)")

    let structured = control.orb(["ws", "switch", UUID().uuidString, "--json"])
    XCTAssertEqual(structured.status, 1, "--json でも RPC エラーは exit 1")
    let error = try XCTUnwrap(try json(structured.stdout)["error"] as? [String: Any])
    XCTAssertEqual(error["code"] as? Int, -32004, "control の code をそのまま載せる")
    XCTAssertTrue(structured.stderr.isEmpty, "--json のエラーは stderr へ二重に出さない: \(structured.stderr)")

    let repeated = control.orb(["--json", "--json", "ws", "list"])
    XCTAssertEqual(
      repeated.status, 0, "--json が何度現れても位置引数にならない: \(repeated.stderr)")
    XCTAssertNotNil(try json(repeated.stdout)["workspaces"], "多重指定でも生 JSON が出る")
  }

  func testUnknownConfigKeyIsRejectedBySetAndUnset() throws {
    let control = try startControlProcess()
    failure(
      control.orb(["config", "set", "nosuch", "1"]), code: 2,
      message: "unknown config key: nosuch", "config set の未知 key")
    failure(
      control.orb(["config", "unset", "nosuch"]), code: 2,
      message: "unknown config key: nosuch", "config unset の未知 key")
  }

  func testWorkspaceFlagHasThreeStatesForConfig() throws {
    let control = try startControlProcess()
    let backgroundId = try workspaceId(control, active: false)

    write(control, ["config", "set", "font-size", "20"], "global 層")
    write(control, ["config", "set", "font-size", "21", "--workspace"], "bare＝アクティブ WS 層")
    write(
      control, ["config", "set", "font-size", "22", "--workspace", "\(backgroundId)"], "背景 WS 層")

    let active = control.orbJSON(["config", "get", "font-size"])
    XCTAssertEqual(active["value"] as? Int, 21, "bare --workspace はアクティブ WS の上書きへ書く")
    XCTAssertEqual(active["scope"] as? String, "workspace", "bare で書いた値の層は workspace")
    let background = control.orbJSON(
      ["config", "get", "font-size", "--workspace", "\(backgroundId)"])
    XCTAssertEqual(background["value"] as? Int, 22, "--workspace <id> は非アクティブ WS へも書ける")

    write(control, ["config", "unset", "font-size", "--workspace"], "アクティブ WS 層の解除")
    let unwound = control.orbJSON(["config", "get", "font-size"])
    XCTAssertEqual(unwound["value"] as? Int, 20, "フラグ無しの set は global 層へ書かれていた")
    XCTAssertEqual(unwound["scope"] as? String, "global")
    XCTAssertEqual(
      control.orbJSON(["config", "get", "font-size", "--workspace", "\(backgroundId)"])["value"]
        as? Int, 22, "別 WS の上書きは巻き添えにならない")
  }

  func testBareWorkspaceFlagKeepsItsMeaningBeforeThePositionals() throws {
    let control = try startControlProcess()

    write(
      control, ["config", "set", "--workspace", "font-size", "23"],
      "前置の bare --workspace（<key> <value> が位置引数として残る）")
    XCTAssertEqual(
      control.orbJSON(["config", "get", "--workspace", "font-size"])["value"] as? Int, 23,
      "前置の bare --workspace の get が <key> を食い違えない")
    XCTAssertEqual(
      control.orbJSON(["config", "get", "font-size", "--workspace", "current"])["value"] as? Int,
      23, "--workspace current はアクティブ WS の <id> へ解決する（bare と同じ層を指す）")
    write(
      control, ["config", "unset", "--workspace", "font-size"],
      "前置の bare --workspace の unset（<key> が残る）")
    XCTAssertNotEqual(
      control.orbJSON(["config", "get", "font-size"])["value"] as? Int, 23,
      "その unset はアクティブ WS の上書きを実際に外す")
  }

  func testWorkspaceFlagIsStrictWhereSpecRequiresAnId() throws {
    let control = try startControlProcess()

    failure(
      control.orb(["tab", "list", "--workspace"]), code: 2,
      message: "--workspace requires an <id>", "tab list の bare --workspace")
    failure(
      control.orb(["tab", "new", "--workspace"]), code: 2,
      message: "--workspace requires an <id>", "tab new の bare --workspace")
    failure(
      control.orb(["tab", "list", "--workspace", "nosuch"]), code: 2,
      message: "invalid workspace id: nosuch", "tab list の非解決トークン")
    failure(
      control.orb(["config", "set", "font-size", "14", "--workspace", "nosuch"]), code: 2,
      message: "invalid workspace id: nosuch", "値が後置された非解決トークン")
    failure(
      control.orb(["config", "set", "--workspace", "nosuch", "font-size", "14"]), code: 2,
      message: "invalid workspace id: nosuch", "値が前置された非解決トークン")
    failure(
      control.orb(["config", "list", "--workspace", "nosuch"]), code: 2,
      message: "invalid workspace id: nosuch", "config list の非解決トークン")
    failure(
      control.orb(["config", "get", "font-size", "--workspace", "nosuch"]), code: 2,
      message: "invalid workspace id: nosuch", "config get の非解決トークン")
    failure(
      control.orb(["config", "unset", "font-size", "--workspace", "nosuch"]), code: 2,
      message: "invalid workspace id: nosuch", "config unset の非解決トークン")

    let activeId = try workspaceId(control, active: true)
    let tabs = try XCTUnwrap(
      control.orbJSON(["tab", "list", "--workspace", "\(activeId)"])["tabs"] as? [[String: Any]])
    XCTAssertFalse(tabs.isEmpty, "--workspace <id> の絞り込みで結果が消えない")
    XCTAssertTrue(
      tabs.allSatisfy { $0["workspaceId"] as? String == activeId }, "指定した WS のタブだけが残る")
    XCTAssertEqual(
      (control.orbJSON(["tab", "list", "--workspace", "current"])["tabs"] as? [[String: Any]])?
        .count, tabs.count, "`current` も `<id>` として解決する")
    XCTAssertEqual(
      (control.orbJSON(["tab", "list", "--workspace", activeId.lowercased()])["tabs"]
        as? [[String: Any]])?.count, tabs.count, "小文字で打った ID でも絞り込みが外れない")

    failure(
      control.orb(["tab", "list", "--workspace", "3"]), code: 2,
      message: "invalid workspace id: 3", "tab list の整数")
    failure(
      control.orb(["ws", "switch", "3"]), code: 2,
      message: "ws switch requires a workspace <id>", "ws switch の整数")

    failure(
      control.orb(["tab", "list", "--workspace", UUID().uuidString]), code: 1,
      message: "workspace not found", "tab list の知らない ID")
  }

  func testJsonResultsCarryTheHistoryPosition() throws {
    let control = try startControlProcess()
    let tab = try XCTUnwrap(control.target.current.tabs.first, "タブが無い")
    let activeId = try workspaceId(control, active: true)

    let sent = try XCTUnwrap(
      control.orbJSON(["tab", "send", "\(tab.id)", "--text", "x"])["seq"] as? Int,
      "tab send --json は {ok, seq} をそのまま出す")
    control.target.deliverReport(
      tab: tab, report: AgentHookReport(agent: "codex", state: "idle"))

    let filtered = control.orbJSON(["tab", "list", "--workspace", "\(activeId)"])
    XCTAssertNotNil(filtered["tabs"] as? [[String: Any]], "前提: 絞った tabs")
    let listed = try XCTUnwrap(filtered["seq"] as? Int, "--workspace で絞っても seq を保つ")
    XCTAssertGreaterThan(listed, sent, "tab list の seq は報告の後の履歴位置（組み直しで 0 に化けていない）")
  }

  func testTabNewOpensInTheNamedWorkspace() throws {
    let control = try startControlProcess()
    let backgroundId = try workspaceId(control, active: false)

    let tabId = try XCTUnwrap(
      control.orbJSON(["tab", "new", "--workspace", "\(backgroundId)"])["tabId"] as? Int,
      "tab new が tabId を返さない")

    let tabs = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    XCTAssertEqual(
      tabs.first { $0["tabId"] as? Int == tabId }?["workspaceId"] as? String, backgroundId,
      "開いたタブは指定した workspace に属する")
  }

  func testTabSendReadsTheBodyFromStdin() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(control.target.current.tabs.first, "タブが無い")

    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        !tab.screenText(scrollback: false)
          .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }, "シェルのプロンプトが描かれない（この後の入力は捨てられうる）")

    let body = "STDIN_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let sent = control.orb(["tab", "send", "\(tab.id)", "--stdin"], stdin: body)
    XCTAssertEqual(sent.status, 0, "--stdin の送信が失敗した: \(sent.stderr)")
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        tab.screenText(scrollback: true).contains(body)
      }, "--stdin で流した本文がタブに現れない")
  }

  func testTabSendRequiresExactlyOneInputSource() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(control.target.current.tabs.first, "タブが無い")

    failure(
      control.orb(["tab", "send", "\(tab.id)", "--text", "hi", "--stdin"]), code: 2,
      message: "pass only one of --text / --stdin", "--text と --stdin の併用")
    failure(
      control.orb(["tab", "send", "\(tab.id)"]), code: 2,
      message: "tab send requires --text or --stdin", "入力源の無指定")
    failure(
      control.orb(["tab", "send", "\(tab.id)", "--stdin"], stdin: ""), code: 2,
      message: "--stdin got no input", "0 バイトの --stdin")

    let whitespace = control.orb(["tab", "send", "\(tab.id)", "--stdin"], stdin: "  \n")
    XCTAssertEqual(whitespace.status, 0, "空白だけの --stdin は通す: \(whitespace.stderr)")
  }

  func testTabAndWorkspaceTargetsResolveFromContext() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(control.target.current.tabs.first)
    let sent = control.orb(
      ["tab", "send", "--text", "x"], env: ControlProcess.enclosingEnv(tab: "\(tab.id)"))
    XCTAssertEqual(sent.status, 0, sent.stderr)
    XCTAssertEqual(sent.stdout, "sent to tab \(tab.id)\n", "送信の宛先は ORBE_TAB のタブ")

    write(control, ["ws", "rename", "current", "l4-current"], "current 宛ての ws rename")
    XCTAssertEqual(
      try workspaceRows(control).first(where: { $0["active"] as? Bool == true })?["name"]
        as? String, "l4-current", "current はアクティブ WS へ解決する")
  }

  func testTabFocusDoesNotFallBackToOrbeTab() {
    failure(
      ControlProcess.orbWithoutServer(
        ["tab", "focus"], env: ControlProcess.enclosingEnv(tab: "1")),
      code: 2,
      message: "tab focus requires a <tab> id", "ORBE_TAB 付きの `tab focus`")
  }

  func testCurrentTabWorksWithTheParentSocketAndAnAliasForIt() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(control.target.current.tabs.first)
    let env = ControlProcess.enclosingEnv(tab: "\(tab.id)")
    let args = ["tab", "text"]
    let direct = ControlProcess.run(ControlProcess.executable("orbe-cli"), args, env: env)
    XCTAssertEqual(direct.status, 0, direct.stderr)

    let alias = TestScratch.caseDir.appendingPathComponent("parent")
    try FileManager.default.createSymbolicLink(
      at: alias, withDestinationURL: TestIsolation.stateDir)
    let isolated = control.orb(
      args,
      env: [
        "ORBE_TAB": "\(tab.id)", "ORBE_SOCK": alias.appendingPathComponent("control.sock").path,
      ])
    XCTAssertEqual(isolated.status, 0, isolated.stderr)
  }

  func testTabCommandsRejectAnInheritedTabOutsideItsInstanceBeforeConnecting() {
    for sock in [ControlProcess.otherSocketPath, nil, ""] as [String?] {
      var env = ["ORBE_TAB": "1"]
      env[OrbePaths.sockEnvVar] = sock
      for args in [["close"], ["text"], ["send", "--text", "x"], ["key", "--key", "enter"]] {
        failure(
          ControlProcess.orbWithoutServer(["tab"] + args, env: env), code: 2,
          message: "no tab in context", "tab \(args) \(env)")
      }
    }
  }

  func testUnknownCommandExitsTwo() {
    for args in [["pane", "list"], ["bogus"], ["help"]] {
      XCTAssertEqual(usageError(args), "error: unknown command: \(args[0])\n", "\(args)")
    }
  }
}
