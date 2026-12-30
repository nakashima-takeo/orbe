import Foundation
import OrbePaths
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentMcpPathTests: OrbeTestCase {
  private struct CodexServer {
    let command: String
    let args: [String]
    let cwd: String
    let envVars: [String]
  }

  private func codexServer(in pluginRoot: URL) throws -> CodexServer {
    let manifest = try XCTUnwrap(
      JSONSerialization.jsonObject(
        with: Data(contentsOf: pluginRoot.appendingPathComponent(".codex-plugin/plugin.json")))
        as? [String: Any])
    let servers = try XCTUnwrap(manifest["mcpServers"] as? [String: [String: Any]])
    let server = try XCTUnwrap(servers[pluginRoot.lastPathComponent], "サーバー名＝プラグイン名")
    return CodexServer(
      command: try XCTUnwrap(server["command"] as? String),
      args: server["args"] as? [String] ?? [],
      cwd: server["cwd"] as? String ?? ".",
      envVars: server["env_vars"] as? [String] ?? [])
  }

  private func requestLines(_ requests: [[String: Any]]) throws -> String {
    try requests.map {
      try XCTUnwrap(String(bytes: JSONSerialization.data(withJSONObject: $0), encoding: .utf8))
    }.joined(separator: "\n") + "\n"
  }

  private func responses(_ stdout: String) -> [[String: Any]] {
    stdout.split(separator: "\n").compactMap {
      try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
  }

  private func tools(_ responses: [[String: Any]], id: Int) -> [Any]? {
    (responses.first { $0["id"] as? Int == id }?["result"] as? [String: Any])?["tools"] as? [Any]
  }

  private func instructions(_ responses: [[String: Any]]) throws -> String? {
    let reply = try XCTUnwrap(responses.first { $0["id"] as? Int == 3 }, "\(responses)")
    return try XCTUnwrap(reply["result"] as? [String: Any])["instructions"] as? String
  }

  private func toolResult(_ responses: [[String: Any]], id: Int) throws -> [String: Any] {
    let call = responses.first { $0["id"] as? Int == id }?["result"] as? [String: Any]
    let text = try XCTUnwrap(
      (call?["content"] as? [[String: Any]])?.first?["text"] as? String, "\(responses)")
    return try XCTUnwrap(
      try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
  }

  private let toolsList: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]
  private let initialize: [String: Any] = ["jsonrpc": "2.0", "id": 3, "method": "initialize"]
  private let spawnTab: [String: Any] = [
    "jsonrpc": "2.0", "id": 2, "method": "tools/call",
    "params": [
      "name": "spawn", "arguments": ["command": "/bin/sleep 600", "select": false],
    ],
  ]

  private func repliesFromANewTab(of control: ControlProcess) throws -> [[String: Any]] {
    let pluginRoot = try ControlProcess.stageCodexPlugin()
    let server = try codexServer(in: pluginRoot)
    let background = try XCTUnwrap(control.target.workspaces.first { $0.name == "background" })
    let requests = TestScratch.caseDir.appendingPathComponent("requests")
    let out = TestScratch.caseDir.appendingPathComponent("responses")
    try Data(try requestLines([toolsList, spawnTab]).utf8).write(to: requests)
    let passed =
      ["PATH=/usr/bin:/bin", "CFFIXED_USER_HOME=\(ShellWord.quoted(TestScratch.caseDir.path))"]
      + server.envVars.map { "${\($0)+\($0)=\"$\($0)\"}" }
    let launch = ControlProcess.shellCommand(
      ["/bin/sh", server.command] + server.args, as: .newGroup)
    let script = TestScratch.caseDir.appendingPathComponent("codex-mcp.sh")
    try Data(
      """
      cd \(ShellWord.quoted(pluginRoot.appendingPathComponent(server.cwd).path))
      /usr/bin/env -i \(passed.joined(separator: " ")) \(launch) \
        < \(ShellWord.quoted(requests.path)) > \(ShellWord.quoted(out.path)).part
      mv \(ShellWord.quoted(out.path)).part \(ShellWord.quoted(out.path))
      exec /bin/sleep 600
      """.utf8
    ).write(to: script)
    _ = try control.target.session.controlSpawn(
      workspaceId: background.id, cwd: nil, command: "/bin/sh \(ShellWord.quoted(script.path))",
      selects: false, openedByJob: false
    ).get()
    XCTAssertTrue(
      waitUntil(ControlProcess.tabSettleTimeout) {
        FileManager.default.fileExists(atPath: out.path)
      }, "タブの中で起動したサーバーが終わらない")
    return responses((try? String(contentsOf: out, encoding: .utf8)) ?? "")
  }

  func testCodexDeclarationConnectsTheBridgeToTheControlServer() throws {
    let control = try startControlProcess()
    var injected: [String: String] = [:]
    OrbeRuntimeEnv.inject(into: &injected, tabId: 1)
    XCTAssertEqual(
      injected["ORBE_MCP_BIN"], BundledResources.root?.appendingPathComponent("bin/orbe-mcp").path,
      "同梱 orbe-mcp の絶対パスが注入される")
    let replies = try repliesFromANewTab(of: control)

    XCTAssertFalse((tools(replies, id: 1) ?? []).isEmpty, "Orbe のツールが並ぶ（空サーバーに落ちていない）")
    let spawned = try toolResult(replies, id: 2)
    XCTAssertNotNil(
      control.target.session.controlResolveTab(
        try XCTUnwrap(spawned["tabId"] as? Int, "\(spawned)")),
      "ツール呼び出しがタブを開く")
  }

  func testCodexInATabOpenedAfterTheSocketIsLostCannotReachTheDefaultOrbe() throws {
    let control = try startControlProcess()
    let defaultStateDir = TestScratch.caseDir.appendingPathComponent("D")
    let support = TestScratch.caseDir.appendingPathComponent("Library/Application Support")
    for directory in [defaultStateDir, support] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try FileManager.default.createSymbolicLink(
      at: support.appendingPathComponent(OrbePaths.channelBundleId),
      withDestinationURL: defaultStateDir)
    let defaultTarget = FakeControlTarget()
    let defaultServer = ControlServer(stateDir: defaultStateDir)
    defaultServer.start(defaultTarget)
    defer { defaultServer.stop() }

    XCTAssertEqual(unlink(ControlServer.shared.socketPath), 0)
    XCTAssertTrue(ControlServer.shared.socketPath.isEmpty)
    let replies = try repliesFromANewTab(of: control)
    XCTAssertEqual(tools(replies, id: 1)?.isEmpty, true, "\(replies)")
    XCTAssertNotNil(replies.first { $0["id"] as? Int == 2 }?["error"], "\(replies)")
    XCTAssertTrue(defaultTarget.spawns.isEmpty)

    let manual = try McpSession(env: ["CFFIXED_USER_HOME": TestScratch.caseDir.path])
    defer { manual.stop() }
    _ = try manual.call("spawn").json()
    XCTAssertEqual(defaultTarget.spawns.count, 1, "手動で起動した orbe-mcp は既定の Orbe に接続する")
  }

  func testCodexDeclarationFromADetachedProcessServesNoTools() throws {
    let control = try startControlProcess()
    let pluginRoot = try ControlProcess.stageCodexPlugin()
    let server = try codexServer(in: pluginRoot)
    let tab = try XCTUnwrap(control.target.workspaces.first { $0.name == "background" }?.tabs.first)
    var injected: [String: String] = [:]
    OrbeRuntimeEnv.inject(into: &injected, tabId: tab.id)
    var env = injected.filter { server.envVars.contains($0.key) }
    env["PATH"] = "/usr/bin:/bin"
    let stdin = try requestLines([toolsList, spawnTab, initialize])
    let tabsBefore = control.target.store.allTabs().count
    func runDetached(_ args: [String]) -> [[String: Any]] {
      responses(
        ControlProcess.runDetached(
          URL(fileURLWithPath: "/bin/sh"), [server.command] + args, env: env, stdin: stdin,
          cwd: pluginRoot.appendingPathComponent(server.cwd).path, child: .newGroup
        ).stdout)
    }

    let codex = runDetached(server.args)
    XCTAssertEqual(tools(codex, id: 1)?.isEmpty, true, "ツールを出さない: \(codex)")
    XCTAssertNotNil(
      codex.first { $0["id"] as? Int == 2 }?["error"], "呼ばれてもエラーを返す: \(codex)")
    XCTAssertEqual(control.target.store.allTabs().count, tabsBefore, "タブが開かない")
    XCTAssertNil(try instructions(codex), "使えないツールを案内しない")

    let others = runDetached([])
    XCTAssertFalse((tools(others, id: 1) ?? []).isEmpty, "CLI 名を渡さない定義ではツールが並ぶ")
    let guidance = try XCTUnwrap(instructions(others))
    XCTAssertTrue(guidance.contains("job_guide"), "ジョブの作り方を案内する")
    let codexReads = 250
    XCTAssertLessThanOrEqual(guidance.unicodeScalars.count, codexReads, "codex には途中までしか見えない")
    XCTAssertFalse(guidance.contains(where: \.isNewline), "codex には最初の行しか見えない")
  }

  @MainActor
  func testHarnessDefinitionConnectsTheBridgeToTheOrbeRunningTheConversation() throws {
    typealias Support = HarnessEngineTestSupport
    let control = try startControlProcess()
    let dump = TestScratch.caseDir.appendingPathComponent("session.json").path
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, launcher: Support.fakeLauncher(defaultArgs: ["--dump-session", dump])))
    }
    defer { Support.shutdown(hub) }
    let sent = try HarnessTestSupport.readJSON(atPath: dump)["params"]?["mcpServers"]?.arrayValue
    let server = try XCTUnwrap(sent?.first { $0["name"]?.stringValue == "orbecontrol" })
    var env = ["PATH": "/usr/bin:/bin", "CFFIXED_USER_HOME": TestScratch.caseDir.path]
    for variable in server["env"]?.arrayValue ?? [] {
      env[try XCTUnwrap(variable["name"]?.stringValue)] = variable["value"]?.stringValue
    }

    let replies = responses(
      ControlProcess.runDetached(
        URL(fileURLWithPath: try XCTUnwrap(server["command"]?.stringValue)),
        server["args"]?.arrayValue?.compactMap(\.stringValue) ?? [], env: env,
        stdin: try requestLines([
          [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "list_workspaces"],
          ],
          [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "job_guide", "arguments": NSNull()],
          ],
        ]), child: .newGroup
      ).stdout)

    let workspaces = try toolResult(replies, id: 1)["workspaces"] as? [[String: Any]]
    XCTAssertEqual(
      workspaces?.compactMap { $0["id"] as? String },
      control.target.workspaces.map(\.id.uuidString), "この Orbe のワークスペースが返る")
    XCTAssertNotNil(try toolResult(replies, id: 2)["examples"], "ジョブのツールも使える")
  }
}
