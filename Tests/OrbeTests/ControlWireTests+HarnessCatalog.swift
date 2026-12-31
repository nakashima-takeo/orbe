import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {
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
      (
        "harness_plugin_register",
        ["repository": "acme/kit", "plugins": ["sales"], "autoUpdate": true]
      ),
      ("harness_plugin_update", ["plugin": "kit"]),
      ("harness_plugin_auto_update_set", ["plugin": "kit", "enabled": true]),
      ("harness_plugin_unregister", ["plugin": "kit"]),
      ("harness_agent_list", read),
      ("harness_priority_list", [:]),
      ("harness_priority_set", ["chain": [["cli": "claude", "model": "opus"]]]),
      ("harness_priority_note_set", ["cli": "claude", "model": "opus", "note": "設計"]),
      ("harness_trust_list", [:]),
      ("harness_trust_revoke", ["path": "/tmp/repo", "kind": "git"]),
    ]
  }

  private func harnessError(_ response: [String: Any]?) -> (code: Int?, message: String?) {
    let error = response?["error"] as? [String: Any]
    return (error?["code"] as? Int, error?["message"] as? String)
  }

  func testHarnessReadVerbsPassBothAxesAndRejectNonAbsoluteDir() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    _ = wire.request(
      id: 1, method: "harness_status",
      params: ["workspaceId": workspace.uuidString, "dir": "/repo"])
    _ = wire.request(id: 2, method: "harness_plugin_list", params: ["dir": "/repo/sub"])
    _ = wire.request(
      id: 3, method: "harness_agent_list", params: ["workspaceId": workspace.uuidString])
    _ = wire.request(id: 4, method: "harness_priority_list")
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .status(workspaceId: workspace, dir: "/repo"),
        .pluginList(workspaceId: nil, dir: "/repo/sub"),
        .agentList(workspaceId: workspace, dir: nil),
        .priorityList,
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

  func testHarnessPluginRegistrationTakesExactlyOneSource() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let input = try XCTUnwrap(HarnessPluginRemoteInput("acme/kit"))

    _ = wire.request(id: 1, method: "harness_plugin_register", params: ["path": "/repo/kit"])
    _ = wire.request(
      id: 2, method: "harness_plugin_register", params: ["repository": "acme/kit"])
    _ = wire.request(
      id: 3, method: "harness_plugin_register",
      params: ["repository": "acme/kit", "plugins": ["sales"], "autoUpdate": true])
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .pluginRegister(.folder("/repo/kit")),
        .pluginRegister(.repository(input, plugins: [], autoUpdate: false)),
        .pluginRegister(.repository(input, plugins: ["sales"], autoUpdate: true)),
      ])

    let refused: [([String: Any], String)] = [
      ([:], "missing path or repository"),
      (["path": "kit"], "invalid path: must be an absolute path"),
      (
        ["path": "/repo/kit", "repository": "acme/kit"],
        "invalid repository: pass only one of path and repository"
      ),
      (["path": "/repo/kit", "plugins": ["sales"]], "invalid plugins: path takes no plugins"),
      (["path": "/repo/kit", "autoUpdate": true], "invalid autoUpdate: path takes no autoUpdate"),
      (
        ["repository": "http://github.com/acme/kit"],
        "invalid repository: pass owner/repo, or an https or SSH URL"
      ),
    ]
    for (index, entry) in refused.enumerated() {
      let response = wire.request(
        id: 10 + index, method: "harness_plugin_register", params: entry.0)
      XCTAssertEqual(harnessError(response).code, -32602, entry.1)
      XCTAssertEqual(harnessError(response).message, entry.1)
    }
    XCTAssertEqual(fake.harnessCalls.count, 3, "拒否した要求は target へ届かない")
  }

  func testHarnessPrioritySetPassesChainAndTreatsNullAsEmpty() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    _ = wire.request(
      id: 1, method: "harness_priority_set",
      params: [
        "chain": [
          ["cli": "codex", "model": "gpt-5", "note": " 実装 "],
          ["cli": "claude", "model": "opus", "note": NSNull()],
        ]
      ])
    _ = wire.request(id: 2, method: "harness_priority_set", params: ["chain": [Any]()])
    _ = wire.request(id: 3, method: "harness_priority_set", params: ["chain": NSNull()])
    XCTAssertEqual(
      fake.harnessCalls,
      [
        .prioritySet(chain: [
          HarnessFallbackCandidate(kind: .codex, model: "gpt-5", note: "実装"),
          HarnessFallbackCandidate(kind: .claude, model: "opus"),
        ]),
        .prioritySet(chain: []),
        .prioritySet(chain: []),
      ])
  }

  func testHarnessPrioritySetRejectsInvalidChains() {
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
        [
          "chain": [
            ["cli": "claude", "model": "opus"], ["cli": "claude", "model": "opus", "note": "設計"],
          ]
        ],
        "invalid chain: duplicate candidate claude:opus"
      ),
      (["chain": [["cli": "claude", "model": "opus", "note": 1]]], "invalid chain[0].note"),
      (
        ["chain": [["cli": "claude", "model": "opus", "note": "a\nb"]]],
        "invalid chain[0].note: must be a single line without newlines"
      ),
    ]
    for (index, entry) in refused.enumerated() {
      let response = wire.request(id: index, method: "harness_priority_set", params: entry.0)
      XCTAssertEqual(harnessError(response).code, -32602, entry.1)
      XCTAssertEqual(harnessError(response).message, entry.1)
    }
    XCTAssertTrue(fake.harnessCalls.isEmpty, "拒否した要求は target へ届かない")
  }

  func testHarnessPriorityNoteSetPassesNormalizedNoteAndRejectsInvalidNotes() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let key = HarnessFallbackCandidateKey(kind: .claude, model: "opus")
    let noteAtLimit = String(repeating: "👍🏽", count: 100)
    let notes: [Any] = [" \(noteAtLimit) ", NSNull()]
    for (index, note) in notes.enumerated() {
      _ = wire.request(
        id: index, method: "harness_priority_note_set",
        params: ["cli": "claude", "model": "opus", "note": note])
    }
    XCTAssertEqual(
      fake.harnessCalls,
      [.priorityNoteSet(key: key, note: noteAtLimit), .priorityNoteSet(key: key, note: nil)])

    let refused: [([String: Any], String)] = [
      (["cli": "gemini", "model": "opus", "note": ""], "invalid cli: pass claude, codex, or agy"),
      (["cli": "claude", "model": " opus", "note": ""], "invalid model"),
      (
        ["cli": "claude", "model": "opus", "note": "a\nb"],
        "invalid note: must be a single line without newlines"
      ),
      (
        ["cli": "claude", "model": "opus", "note": "a\tb"],
        "invalid note: contains unsupported control or hidden characters"
      ),
      (
        ["cli": "claude", "model": "opus", "note": noteAtLimit + "a"],
        "invalid note: must be at most 200 Unicode scalars"
      ),
    ]
    for (index, entry) in refused.enumerated() {
      let response = wire.request(
        id: 10 + index, method: "harness_priority_note_set", params: entry.0)
      XCTAssertEqual(harnessError(response).code, -32602, entry.1)
      XCTAssertEqual(harnessError(response).message, entry.1)
    }
    XCTAssertEqual(fake.harnessCalls.count, 2, "拒否した要求は target へ届かない")
  }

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
        "harness_status", "harness_plugin_list", "harness_plugin_set", "harness_agent_list",
        "harness_priority_list", "harness_priority_set", "harness_priority_note_set",
        "harness_trust_list", "harness_trust_revoke", "harness_plugin_register",
        "harness_plugin_update", "harness_plugin_auto_update_set", "harness_plugin_unregister",
      ], "ハーネスの動詞はこれだけで、信頼を付与する動詞を持たない")
  }
}
