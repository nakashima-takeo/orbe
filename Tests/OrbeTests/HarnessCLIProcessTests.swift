import Foundation
import XCTest

@testable import Orbe

/// 実 `orb harness`（`orbe-cli`）を子プロセスで起動し、実 `WindowController` の設定 DB を読み書きできることと、`orbe-mcp`
/// がハーネスの動詞を一切出さないことを固定する。
///
/// 壊れると何が起きるか: CLI が組み立てる method 名・params のキーと値（`scope`・`enabled: null`・`chain`）はここでしか検証できない。
/// `unset` が `enabled: false` を送ると exit 0 のまま無効化が書かれる。ハーネスの動詞が MCP に漏れると、AI が設定や信頼を
/// 書き換えられる。
///
/// 重要: 実 `NSWindow` に `SurfaceView` を接続する（GhosttyKit 必須）。純ロジック検証ではない。
final class HarnessCLIProcessTests: OrbeTestCase {
  func testHarnessSubcommandsReadAndWriteTheConfigDatabase() throws {
    let control = try startControlProcess()
    func run(_ args: [String]) -> String {
      let outcome = control.orb(["harness"] + args)
      XCTAssertEqual(outcome.status, 0, "orb harness \(args) が exit 0 でない: \(outcome.stderr)")
      return outcome.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    let status = control.orbJSON(["harness", "status"])
    XCTAssertNotNil(status["seq"], "--json は control の result を seq ごと出す")
    XCTAssertEqual(status["targetPath"] as? String, "/tmp")
    let workspace = try XCTUnwrap((status["workspace"] as? [String: Any])?["id"] as? String)

    XCTAssertEqual(
      run(["plugin", "disable", "kit", "--workspace", "current"]),
      "ok: kit disabled [workspace:\(workspace)]")
    XCTAssertEqual(
      run(["plugin", "list"]), "kit\torphaned\t-\tdisabled(ws)\t-\t-\t-\t-\t-\t-",
      "カタログに無いプラグインの設定を確認できる")
    XCTAssertEqual(
      run(["plugin", "unset", "kit", "--workspace", workspace]),
      "unset: kit [workspace:\(workspace)] (effective: enabled)")
    XCTAssertEqual(run(["plugin", "list"]), "")

    XCTAssertEqual(
      run(["priority", "set", "claude:opus", "codex:gpt-5", "--role", "review"]),
      "ok: role review = claude:opus,codex:gpt-5 [global]")
    XCTAssertEqual(
      run(["priority", "list"]),
      "default\t-\t-\tunset\t-\t-\nreview\torphaned\tclaude:opus,codex:gpt-5\tglobal\t"
        + "claude:opus,codex:gpt-5\t-")
    XCTAssertEqual(
      run(["priority", "set", "--empty", "--workspace", workspace]),
      "ok: default = (empty) [workspace:\(workspace)]")
    XCTAssertEqual(run(["priority", "unset", "--role", "review"]), "unset: role review [global]")
    XCTAssertEqual(
      run(["priority", "list"]), "default\t-\t-\tworkspace\t-\t(empty)", "WS の空の上書きは (empty)")

    XCTAssertEqual(run(["trust", "list"]), "")
    XCTAssertEqual(run(["trust", "revoke", "/gone/repo"]), "not trusted: /gone/repo")

    let missing = control.orb(["harness", "status", "--dir", "/tmp/orbe-no-such-dir"])
    XCTAssertEqual(missing.status, 1, "実在しない --dir は control が拒否する")
    XCTAssertTrue(
      missing.stderr.contains("-32602: invalid dir: not an existing directory"), missing.stderr)
    let invalidModel = control.orb(["harness", "priority", "set", "gemini:pro"])
    XCTAssertEqual(invalidModel.status, 1, "CLI 名の語彙は control が検証する")
  }

  /// `orbe-mcp` の `tools/list` にハーネスの動詞は無く、`tools/call` で名指ししても `-32602 unknown tool` で拒否する。
  func testHarnessVerbsAreNotExposedThroughOrbeMcp() throws {
    let harnessVerbs = ControlServer.verbs.keys.filter { $0.hasPrefix("harness_") }
    XCTAssertEqual(harnessVerbs.count, 8)
    let listed = Set(ControlProcess.mcpToolsList().compactMap { $0["name"] as? String })
    XCTAssertFalse(listed.isEmpty)
    XCTAssertTrue(listed.isDisjoint(with: harnessVerbs), "tools/list にハーネスの動詞が出ている")

    for (index, verb) in harnessVerbs.sorted().enumerated() {
      let request: [String: Any] = [
        "jsonrpc": "2.0", "id": index, "method": "tools/call",
        "params": ["name": verb, "arguments": [String: Any]()],
      ]
      let line = try XCTUnwrap(
        String(bytes: try JSONSerialization.data(withJSONObject: request), encoding: .utf8))
      let outcome = ControlProcess.run(
        ControlProcess.executable("orbe-mcp"), [], env: ControlProcess.childEnv(),
        stdin: line + "\n")
      let response = try XCTUnwrap(
        outcome.stdout.split(separator: "\n").first.flatMap {
          try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }, "\(verb): \(outcome.stdout)")
      let error = response["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32602, verb)
      XCTAssertEqual(error?["message"] as? String, "unknown tool", verb)
    }
  }
}
