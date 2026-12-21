import Foundation
import XCTest

@testable import Orbe

/// ハーネスの統一カタログと設定 DB の 8 動詞の params のキー・プロトコル層の検証（必須・語彙・識別子・優先順の入れ子・絶対パスの
/// 字句）と、型の決まった値の target への配線を固定する。
///
/// 壊れると何が起きるか: `scope` の綴り違いや `global` に添えた `workspaceId` が既定へフォールバックし、指定と違う層の設定が書き換わる。
/// 相対パスの `dir` が実行時の作業ディレクトリから解かれ、別のリポジトリを検査する。優先順の重複や知らない CLI が保存まで届く。
/// `null`（解除）と空配列（空の上書き）が取り違えられ、workspace の優先順が継承へ戻る。
extension ControlWireTests {
  /// 8 動詞の正しい params 一式（`validRequests` の一部）。書込の 2 動詞は全引数が検証の対象になるよう workspace スコープで送る。
  var harnessRequests: [(method: String, params: [String: Any])] {
    let ws = Self.workspace
    let read: [String: Any] = ["workspaceId": ws, "dir": "/tmp"]
    return [
      ("harness_status", read),
      ("harness_plugin_list", read),
      (
        "harness_plugin_set",
        ["plugin": "kit", "enabled": false, "scope": "workspace", "workspaceId": ws]
      ),
      ("harness_role_list", read),
      ("harness_priority_list", read),
      (
        "harness_priority_set",
        [
          "role": "kit:review", "chain": [["cli": "claude", "model": "opus"]],
          "scope": "workspace", "workspaceId": ws,
        ]
      ),
      ("harness_trust_list", [:]),
      ("harness_trust_revoke", ["path": "/tmp/repo", "kind": "git"]),
    ]
  }

  private func harnessError(_ response: [String: Any]?) -> (code: Int?, message: String?) {
    let error = response?["error"] as? [String: Any]
    return (error?["code"] as? Int, error?["message"] as? String)
  }

  /// 読取 4 動詞は `workspaceId` と `dir` を独立に target へ渡し、省略は `nil`（既定の解決は target）。相対パス・`~`・
  /// 制御文字を含む `dir` はファイルシステムに触れる前に拒否する。
  func testHarnessReadVerbsPassBothAxesAndRejectNonAbsoluteDir() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    _ = wire.request(
      id: 1, method: "harness_status",
      params: ["workspaceId": workspace.uuidString, "dir": "/repo"])
    _ = wire.request(id: 2, method: "harness_plugin_list", params: ["dir": "/repo/sub"])
    _ = wire.request(
      id: 3, method: "harness_role_list", params: ["workspaceId": workspace.uuidString])
    _ = wire.request(id: 4, method: "harness_priority_list")
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .status(workspaceId: workspace, dir: "/repo"),
        .pluginList(workspaceId: nil, dir: "/repo/sub"),
        .roleList(workspaceId: workspace, dir: nil),
        .priorityList(workspaceId: nil, dir: nil),
      ])

    for (index, dir) in ["repo", "~/repo", "", " /repo", "/repo\n", "/re\u{7F}po"].enumerated() {
      let response = wire.request(id: 10 + index, method: "harness_status", params: ["dir": dir])
      XCTAssertEqual(harnessError(response).code, -32602, dir.debugDescription)
      XCTAssertEqual(
        harnessError(response).message, "invalid dir: must be an absolute path",
        dir.debugDescription)
    }
    XCTAssertEqual(fake.harnessCalls.count, 4, "拒否した要求は target へ届かない")
  }

  /// `harness_plugin_set` は `enabled` の `null` を解除として渡し、`scope` の語彙・`global` と `workspaceId` の併用・
  /// プラグイン名の字句を target より前に拒否する。
  func testHarnessPluginSetPassesTypedScopeAndRejectsInvalidArguments() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    _ = wire.request(
      id: 1, method: "harness_plugin_set",
      params: ["plugin": "kit", "enabled": true, "scope": "global"])
    _ = wire.request(
      id: 2, method: "harness_plugin_set",
      params: ["plugin": "kit", "enabled": NSNull(), "scope": "workspace"])
    _ = wire.request(
      id: 3, method: "harness_plugin_set",
      params: [
        "plugin": "kit", "enabled": false, "scope": "workspace",
        "workspaceId": workspace.uuidString,
      ])
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .pluginSet(plugin: "kit", enabled: true, scope: .global),
        .pluginSet(plugin: "kit", enabled: nil, scope: .workspace(nil)),
        .pluginSet(plugin: "kit", enabled: false, scope: .workspace(workspace)),
      ])

    let refused: [([String: Any], String)] = [
      (
        ["plugin": "kit", "enabled": true, "scope": "ws"], "invalid scope: pass global or workspace"
      ),
      (
        ["plugin": "kit", "enabled": true, "scope": "global", "workspaceId": Self.workspace],
        "invalid workspaceId: scope global takes no workspaceId"
      ),
      (["plugin": "Kit", "enabled": true, "scope": "global"], "invalid plugin: Kit"),
      (["plugin": "", "enabled": true, "scope": "global"], "invalid plugin"),
      (["plugin": "kit:x", "enabled": true, "scope": "global"], "invalid plugin: kit:x"),
      (["enabled": "yes", "scope": 1], "invalid enabled"),
    ]
    for (index, entry) in refused.enumerated() {
      let response = wire.request(id: 10 + index, method: "harness_plugin_set", params: entry.0)
      XCTAssertEqual(harnessError(response).code, -32602, entry.1)
      XCTAssertEqual(harnessError(response).message, entry.1)
    }
    XCTAssertEqual(fake.harnessCalls.count, 3, "拒否した要求は target へ届かない")
  }

  /// `harness_priority_set` は `chain` の `null`（解除）と `[]`（空の上書き）を区別して渡す。全体の既定は `role` を省く。
  func testHarnessPrioritySetDistinguishesClearFromEmptyChain() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    _ = wire.request(
      id: 1, method: "harness_priority_set",
      params: [
        "chain": [["cli": "codex", "model": "gpt-5"], ["cli": "claude", "model": "opus"]],
        "scope": "global",
      ])
    _ = wire.request(
      id: 2, method: "harness_priority_set",
      params: ["role": "review", "chain": [Any](), "scope": "workspace"])
    _ = wire.request(
      id: 3, method: "harness_priority_set",
      params: ["role": "kit:review", "chain": NSNull(), "scope": "workspace"])
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .prioritySet(
          role: nil,
          chain: [
            HarnessFallbackCandidate(kind: .codex, model: "gpt-5"),
            HarnessFallbackCandidate(kind: .claude, model: "opus"),
          ], scope: .global),
        .prioritySet(role: "review", chain: [], scope: .workspace(nil)),
        .prioritySet(role: "kit:review", chain: nil, scope: .workspace(nil)),
      ])
  }

  /// 候補列の上限・入れ子のフィールド・CLI の語彙・モデル名・重複と、役割名の字句は、場所付きの -32602 で拒否する。
  func testHarnessPrioritySetRejectsInvalidChainsAndRoles() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let tooMany = (0...HarnessFallbackCandidate.maxChainCount).map {
      ["cli": "claude", "model": "m\($0)"]
    }
    let refused: [([String: Any], String)] = [
      (["chain": tooMany], "invalid chain: at most 64 candidates allowed"),
      (["chain": [["cli": "claude"]]], "missing chain[0].model"),
      (
        ["chain": [["cli": "claude", "model": "opus", "effort": "high"]]],
        "unknown chain[0].effort"
      ),
      (["chain": [["cli": 1, "model": "opus"]]], "invalid chain[0].cli"),
      (
        ["chain": [["cli": "claude", "model": "a"], ["cli": "gemini", "model": "b"]]],
        "invalid chain[1].cli: pass claude, codex, or agy"
      ),
      (["chain": [["cli": "claude", "model": " opus"]]], "invalid chain[0].model"),
      (
        ["chain": [["cli": "claude", "model": "opus"], ["cli": "claude", "model": "opus"]]],
        "invalid chain: duplicate candidate claude:opus"
      ),
      (["role": "Review", "chain": NSNull()], "invalid role: Review"),
      (["chain": NSNull(), "scope": "everywhere"], "invalid scope: pass global or workspace"),
    ]
    for (index, entry) in refused.enumerated() {
      var params = entry.0
      if params["scope"] == nil { params["scope"] = "global" }
      let response = wire.request(id: index, method: "harness_priority_set", params: params)
      XCTAssertEqual(harnessError(response).code, -32602, entry.1)
      XCTAssertEqual(harnessError(response).message, entry.1)
    }
    XCTAssertTrue(fake.harnessCalls.isEmpty, "拒否した要求は target へ届かない")
  }

  /// `harness_trust_revoke` は絶対パスの字句と `kind` の語彙だけを検証し、削除済みのパスもそのまま target へ渡す。
  /// 信頼を付与する動詞は表に無い。
  func testHarnessTrustRevokeChecksPathAndKindAndNoVerbGrantsTrust() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    _ = wire.request(
      id: 1, method: "harness_trust_revoke", params: ["path": "/gone/repo", "kind": "directory"])
    _ = wire.request(id: 2, method: "harness_trust_revoke", params: ["path": "/gone/repo/"])
    _ = wire.request(id: 3, method: "harness_trust_list")
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .trustRevoke(path: "/gone/repo", kind: .directory),
        .trustRevoke(path: "/gone/repo/", kind: nil), .trustList,
      ])

    let refused: [([String: Any], String)] = [
      (["path": "repo"], "invalid path: must be an absolute path"),
      (["path": "/repo\t"], "invalid path: must be an absolute path"),
      (["path": "/repo", "kind": "worktree"], "invalid kind: pass git or directory"),
    ]
    for (index, entry) in refused.enumerated() {
      let response = wire.request(id: 10 + index, method: "harness_trust_revoke", params: entry.0)
      XCTAssertEqual(harnessError(response).code, -32602, entry.1)
      XCTAssertEqual(harnessError(response).message, entry.1)
    }
    XCTAssertEqual(fake.harnessCalls.count, 3)

    let harnessVerbs = ControlServer.verbs.keys.filter { $0.hasPrefix("harness_") }
    XCTAssertEqual(
      Set(harnessVerbs),
      [
        "harness_status", "harness_plugin_list", "harness_plugin_set", "harness_role_list",
        "harness_priority_list", "harness_priority_set", "harness_trust_list",
        "harness_trust_revoke",
      ], "ハーネスの動詞はこの 8 つだけで、信頼を付与する動詞を持たない")
  }
}
