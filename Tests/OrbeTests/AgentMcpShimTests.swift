import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentMcpShimTests: OrbeTestCase {
  private static let delegatedMarker = "delegated"
  private static let otherChannel = "dev.orbe.app.other"

  private var work: URL!
  private var pluginRoot: URL!
  private var codexPluginRoot: URL!
  private var mcpBin: URL!
  private var mcpLog: URL!

  override func setUpWithError() throws {
    work = TestScratch.caseDir.appendingPathComponent("AgentMcpShimTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    pluginRoot = try ControlProcess.stagePlugin()
    codexPluginRoot = try ControlProcess.stageCodexPlugin()
    mcpLog = work.appendingPathComponent("mcp.log")
    mcpBin = work.appendingPathComponent("orbe-mcp")
    let script = """
      #!/bin/sh
      cat > "\(mcpLog.path)"
      echo \(Self.delegatedMarker)
      """
    try Data(script.utf8).write(to: mcpBin)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mcpBin.path)
  }

  private enum Definition: CaseIterable {
    case claude
    case agy
    case codex
  }

  private func launch(_ definition: Definition) throws -> (argv: [String], cwd: String) {
    let (root, file) =
      switch definition {
      case .claude: (pluginRoot!, ".claude-plugin/plugin.json")
      case .agy: (pluginRoot!, "mcp_config.json")
      case .codex: (codexPluginRoot!, ".codex-plugin/plugin.json")
      }
    let manifest = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(file)))
        as? [String: Any])
    let servers = try XCTUnwrap(manifest["mcpServers"] as? [String: [String: Any]], file)
    let server = try XCTUnwrap(servers[root.lastPathComponent], "\(file): サーバー名＝プラグイン名")
    let command = try XCTUnwrap(server["command"] as? String, file)
    let args = server["args"] as? [String] ?? []
    switch definition {
    case .claude:
      return (
        [command.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: root.path)] + args,
        work.path
      )
    case .agy:
      return ([command] + args, root.path)
    case .codex:
      return ([command] + args, root.appendingPathComponent(server["cwd"] as? String ?? ".").path)
    }
  }

  private func runShim(
    _ definition: Definition, bundleId: String?, withMcpBin: Bool = true, stdin: [String]
  ) throws -> [String] {
    var env = ["PATH": "/usr/bin:/bin"]
    if withMcpBin { env["ORBE_MCP_BIN"] = mcpBin.path }
    if let bundleId { env["ORBE_BUNDLE_ID"] = bundleId }
    let (argv, cwd) = try launch(definition)
    let outcome = ControlProcess.run(
      URL(fileURLWithPath: "/bin/sh"), argv, env: env,
      stdin: stdin.joined(separator: "\n") + "\n", cwd: cwd)
    XCTAssertEqual(outcome.status, 0, "\(definition): \(outcome.stderr)")
    return outcome.stdout.split(separator: "\n").map(String.init)
  }

  private let toolsList = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#

  private func assertDelegated(_ out: [String], file: StaticString = #filePath, line: UInt = #line)
  {
    XCTAssertEqual(out, [Self.delegatedMarker], file: file, line: line)
    XCTAssertEqual(
      try? String(contentsOf: mcpLog, encoding: .utf8), toolsList + "\n", "stdin がそのまま渡る",
      file: file, line: line)
  }

  private func assertEmptyServer(
    _ out: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    let reply = out.count == 1 ? try? JSONSerialization.jsonObject(with: Data(out[0].utf8)) : nil
    let result = (reply as? [String: Any])?["result"] as? [String: Any]
    XCTAssertEqual((reply as? [String: Any])?["id"] as? Int, 1, "\(out)", file: file, line: line)
    XCTAssertEqual((result?["tools"] as? [Any])?.isEmpty, true, "\(out)", file: file, line: line)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: mcpLog.path), "orbe-mcp は起こさない", file: file, line: line
    )
  }

  func testMatchingChannelExecsTheTabsBridge() throws {
    for definition in Definition.allCases {
      try? FileManager.default.removeItem(at: mcpLog)
      assertDelegated(
        try runShim(definition, bundleId: StateDir.channelBundleId, stdin: [toolsList]))
    }
  }

  func testMismatchedChannelIsEmptyServer() throws {
    for definition in Definition.allCases {
      assertEmptyServer(try runShim(definition, bundleId: Self.otherChannel, stdin: [toolsList]))
    }
  }

  func testEmptyServerAnswersHandshakeWithoutTools() throws {
    let out = try runShim(
      .claude, bundleId: nil, withMcpBin: false,
      stdin: [
        #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#,
        #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        "not json",
        #"{"jsonrpc":"2.0","id":"s","method":"tools/list"}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#,
        #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_tabs"}}"#,
      ])
    let replies = out.compactMap {
      try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
    XCTAssertEqual(replies.count, 4, "\(out)")
    guard replies.count == 4 else { return }

    let initialize = replies[0]["result"] as? [String: Any]
    XCTAssertEqual(initialize?["protocolVersion"] as? String, "2025-03-26", "要求の版をそのまま返す")
    XCTAssertEqual((initialize?["capabilities"] as? [String: Any])?.isEmpty, true, "tools を名乗らない")
    XCTAssertEqual(replies[1]["id"] as? String, "s")
    XCTAssertEqual(((replies[1]["result"] as? [String: Any])?["tools"] as? [Any])?.isEmpty, true)
    XCTAssertEqual(replies[2]["id"] as? Int, 3)
    XCTAssertNotNil(replies[2]["result"])
    XCTAssertEqual((replies[3]["error"] as? [String: Any])?["code"] as? Int, -32601)
  }
}
