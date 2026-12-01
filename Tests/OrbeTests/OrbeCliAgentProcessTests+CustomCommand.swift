import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `orb agent` / `orb config` / `orbe-mcp` におけるカスタム起動コマンドのプロセス境界契約。
///
/// 壊れると何が起きるか: `orb agent list` の 3 列表示（PATH 未検出時の `-` 含む）や `--workspace` 指定が壊れる、
/// `orb config set` が正規化前の生値を表示する・構文違反を exit 1 で弾かない、
/// PATH 未検出のカスタム起動コマンドで `orb agent spawn` が実タブ起動できない、
/// MCP の `list_agents` が指定 WS の `path: null` / `launchCommand` を返さない。
extension OrbeCliAgentProcessTests {
  private func makeWrapperScript(marker: String) throws -> String {
    let dir = TestScratch.caseDir.appendingPathComponent("custom-bin", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let wrapper = dir.appendingPathComponent("wrap-codex.sh")
    let body = "#!/bin/sh\necho \"\(marker) ENV=$ORBE_WRAP_ENV ARGS=$*\"\nexec cat\n"
    try Data(body.utf8).write(to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
    return wrapper.path
  }

  /// `orb agent list --workspace` は `<id>` 必須で、bare・非解決トークンは exit 2、未知 UUID は exit 1 で弾く。
  func testAgentListWorkspaceFlagRequiresValidId() throws {
    let control = try startControlProcess(workspaces: ["main"])

    let bare = control.orb(["agent", "list", "--workspace"])
    XCTAssertEqual(bare.status, 2, bare.stderr)
    XCTAssertTrue(bare.stderr.contains("--workspace requires an <id>"), bare.stderr)

    let invalid = control.orb(["agent", "list", "--workspace", "nosuch"])
    XCTAssertEqual(invalid.status, 2, invalid.stderr)
    XCTAssertTrue(invalid.stderr.contains("invalid workspace id: nosuch"), invalid.stderr)

    let missing = control.orb(["agent", "list", "--workspace", UUID().uuidString])
    XCTAssertEqual(missing.status, 1, missing.stderr)
    XCTAssertTrue(missing.stderr.contains("workspace not found"), missing.stderr)
  }

  /// `orb config set` の正規化出力・構文違反拒否、`orb agent list [--workspace]` の 3 列出力、
  /// PATH 未検出のカスタム起動コマンドによる `orb agent spawn` 実タブ起動、および MCP `list_agents` を
  /// 1 本の起動プロセス上でまとめて確かめる。
  func testCustomLaunchCommandAcrossOrbConfigListSpawnAndMcp() throws {
    let marker = "CUSTOM_CODEX_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let wrapperPath = try makeWrapperScript(marker: marker)
    let control = try startControlProcess(workspaces: ["main", "background"])
    let wsList = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    let bgId = try XCTUnwrap(wsList.first { $0["active"] as? Bool == false }?["id"] as? String)

    // 構文違反は exit 1（RPC -32602）、妥当値は前後スペース正規化後の値を出力する。
    let bad = control.orb(["config", "set", "agent-command-codex", "if true; then codex"])
    XCTAssertEqual(bad.status, 1, "POSIX 構文違反は RPC エラー exit 1: \(bad.stderr)")
    XCTAssertTrue(bad.stderr.contains("-32602"), bad.stderr)

    let cmd = "ORBE_WRAP_ENV=from-bg '\(wrapperPath)' --custom"
    let setOk = control.orb([
      "config", "set", "agent-command-codex", "  \(cmd)  ", "--workspace", bgId,
    ])
    XCTAssertEqual(setOk.status, 0, setOk.stderr)
    XCTAssertEqual(setOk.stdout, "ok: agent-command-codex = \(cmd) [workspace]\n")

    // 人間向け出力は PATH 未検出＋カスタムで `codex\t-\t<launchCommand>`、アクティブ WS は空。
    let mainList = control.orb(["agent", "list"])
    XCTAssertEqual(mainList.status, 0, mainList.stderr)
    XCTAssertTrue(mainList.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

    let bgPlain = control.orb(["agent", "list", "--workspace", bgId])
    XCTAssertEqual(bgPlain.status, 0, bgPlain.stderr)
    XCTAssertEqual(bgPlain.stdout, "codex\t-\t\(cmd)\n")

    // MCP `list_agents` でも同じ対象 WS 解決（path: null + launchCommand）が返る。
    let mcpAgents = try XCTUnwrap(
      control.mcpJSON("list_agents", ["workspaceId": bgId])["agents"] as? [[String: Any]])
    XCTAssertEqual(mcpAgents.count, 1)
    XCTAssertEqual(mcpAgents[0]["command"] as? String, "codex")
    XCTAssertTrue(mcpAgents[0]["path"] is NSNull)
    XCTAssertEqual(mcpAgents[0]["launchCommand"] as? String, cmd)

    // PATH 未検出の codex を背景 WS でカスタム起動コマンド経由で実タブ起動する。
    let spawned = control.orbJSON([
      "agent", "spawn", "codex", "--workspace", bgId, "--text", "hello-custom",
    ])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int)
    let agent = try XCTUnwrap(spawned["agent"] as? [String: Any])
    XCTAssertTrue(agent["path"] is NSNull)
    XCTAssertEqual(agent["launchCommand"] as? String, cmd)
    let screen = waitForTabText(control, tab: tab, contains: marker)
    XCTAssertTrue(
      screen.contains("\(marker) ENV=from-bg ARGS=--custom -- hello-custom"),
      "カスタム起動コマンドの環境変数前置と追加引数が実タブへ届いている: \(screen)")

    // unset で解除され、背景 WS の一覧が空へ戻る。
    let unset = control.orb(["config", "unset", "agent-command-codex", "--workspace", bgId])
    XCTAssertEqual(unset.status, 0, unset.stderr)
    XCTAssertEqual(
      (control.orbJSON(["agent", "list", "--workspace", bgId])["agents"] as? [[String: Any]])?
        .count, 0)
  }
}
