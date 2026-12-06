import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 問い合わせ FIFO・3 CLI 自前ツール自動許可・終了/中断後の許可ガード優先・
/// `/` 入力ルーティング・親モデル切替/キャッシュ共有・未読完了フラグの検証。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  // MARK: - 自前ツール自動許可とガード優先

  /// 3 CLI（`claude` / `codex` / `agy`）で自前 `orbeharness` ツール許可は `.autoApproved` で即選択され、
  /// 他サーバーは問い合わせ待ちへ入る。中断・終了後の自前ツール許可は `.autoApproved` を記録せず `.cancelled` を返す。
  func testSelfToolPermissionAutoApprovedAcrossClisAndGuardedAfterInterruptOrClose() throws {
    for kind in [HarnessAgentKind.claude, .codex, .agy] {
      let hub = try Support.awaitMain {
        try await HarnessHub.start(Support.makeOptions(kind: kind))
      }
      defer { Support.shutdown(hub) }

      hub.submitHuman("!mcp-permission orbeharness Skill\n!mcp-permission other external")
      let external = try Support.waitForPermission(in: hub, title: "external", sessionId: "s1")
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .permission)
      XCTAssertTrue(
        hub.entries(forSession: "s1").contains(.autoApproved(title: "Skill")), "\(kind)")
      try hub.answer(inquiryId: external.id, with: .permission(optionId: "reject"))
      Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
      let text = Support.messages(in: hub, sessionId: "s1")
      XCTAssertTrue(text.contains("permission: allow"), "\(kind): 自前ツールは自動許可")
      XCTAssertTrue(text.contains("permission: reject"), "\(kind): 他サーバーは手動応答")
    }

    // 中断・終了整理直後にエージェントが自前ツール permission を送っても autoApproved されず cancelled になる。
    try assertLateSelfPermissionCancelled(label: "interrupt") { _ = $0.interrupt() }
    try assertLateSelfPermissionCancelled(label: "shutdown") { $0.prepareShutdown() }
  }

  private func assertLateSelfPermissionCancelled(
    label: String, trigger: (HarnessHub) -> Void
  ) throws {
    let promptFlag = TestScratch.caseDir.appendingPathComponent("prompt-\(label).flag").path
    let outcomePath = TestScratch.caseDir.appendingPathComponent("late-perm-\(label).json").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "late_perm_\(label).py",
      body: Self.lateSelfPermissionPython(promptFlag: promptFlag, outcomePath: outcomePath)
    )
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman("start")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: promptFlag) },
      timeout: Support.timeout, "\(label): session/prompt がアダプタへ届く")
    trigger(hub)

    var recorded: HarnessJSONValue?
    pumpMain(
      until: {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: outcomePath)) else {
          return false
        }
        recorded = HarnessJSONValue.parse(line: data)
        return recorded != nil
      },
      timeout: Support.timeout, "\(label): 許可要求の応答 JSON が原子書込される")
    XCTAssertEqual(recorded?["outcome"]?["outcome"]?.stringValue, "cancelled", label)
    XCTAssertFalse(
      hub.entries(forSession: "s1").contains { if case .autoApproved = $0 { true } else { false } },
      "\(label): 自前ツールでも .autoApproved を記録しない（対: 本テスト前半の 3 CLI 自動許可）")
  }

  // MARK: - FIFO 問い合わせと同期再開

  /// 通常 `permission`（ブロッキング）と `AskUserQuestion`（ノンブロッキング）は単一 FIFO に並び、
  /// `AskUserQuestion` の回答時は `answer()` と同一ターン内で同期的に `.userAnswered` と再開投入が行われる。
  func testPermissionAndAskUserQuestionFifoOrderAndSynchronousResume() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider, store: store))
    }
    defer { Support.shutdown(hub) }

    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "どちらにしますか",
            "header": "選択",
            "options": [["label": "A", "description": "案A"]],
            "multiSelect": false,
          ]
        ]
      ]
    )
    let rootPrompt = [
      askLine,
      try Support.toolLine(
        "Agent", ["role": "worker", "prompt": "!permission gate-child\n!say done"]),
    ].joined(separator: "\n")
    hub.submitHuman(rootPrompt)

    pumpMain(
      until: { hub.inquiries.count == 2 && hub.sessionSnapshot(id: "s1")?.state == .waitingUser },
      timeout: Support.timeout,
      "質問と許可要求が単一 FIFO に並ぶ"
    )
    XCTAssertEqual(hub.inquiries.map(\.id), ["q1", "p1"])
    XCTAssertEqual(hub.currentInquiry?.id, "q1")

    // 不正回答ではキューが維持される。
    XCTAssertThrowsError(try hub.answer(inquiryId: "q1", with: .question(answers: [])))
    XCTAssertEqual(hub.inquiries.map(\.id), ["q1", "p1"])

    // AskUserQuestion 回答は同一ターン内で同期的に .userAnswered 記録・wait 解除・working 遷移。
    try hub.answer(inquiryId: "q1", with: .question(answers: ["A"]))
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains(.userAnswered(question: "q1", answers: ["A"])))
    XCTAssertFalse(hub.sessionSnapshot(id: "s1")?.waits.contains(.user("q1")) ?? true)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .working)
    XCTAssertEqual(hub.inquiries.map(\.id), ["p1"])

    // 質問回答は入力履歴に含めない。
    XCTAssertEqual(try store.loadInputHistory(cwd: hub.cwd).count, 1)

    try hub.answer(inquiryId: "p1", with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
  }

  // MARK: - 入力ルーティング・モデル切替・キャッシュ共有・未読完了フラグ

  /// 空入力は無視し、`/` 入力・非割込キュー積込・モデル切替（成功/拒否/子継承/キャッシュ共有）・
  /// `config_option_update`・`hasUnreadCompletion` の遷移が契約どおり動く。
  func testHumanInputSlashRoutingModelSwitchCachingAndUnreadCompletion() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.skills["greet"] = .init(
      name: "greet", directory: "/skills/greet", body: "!say from-skill")
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))

    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(kind: .claude, contextProvider: provider))
    }
    var unreadEvents: [Bool] = []
    _ = hub.addObserver {
      if case .unreadCompletionChanged(let value) = $0 { unreadEvents.append(value) }
    }

    hub.submitHuman("   \n\t  ")
    XCTAssertEqual(try store.loadInputHistory(cwd: hub.cwd), [], "空白のみ入力は履歴へ残さない")
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s1")?.state, .idle,
      "空白のみ入力ではターンを開始しない（対: 本テスト直後の /greet 投入直後の .working）")

    // /model（一覧）・未知モデル拒否・有効モデル切替とキャッシュ共有。
    try assertSlashModelAndCacheSync(hub: hub, registry: registry, store: store)

    // /greet スキル起動と未読完了フラグ。
    hub.submitHuman("/greet")
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s1")?.state, .working,
      "有効入力投入の同期直後に .working へ遷移する（対: 本テスト冒頭の空白のみ入力）")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    XCTAssertTrue(hub.hasUnreadCompletion)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("from-skill"))
    hub.consumeUnreadCompletion()
    XCTAssertFalse(hub.hasUnreadCompletion)

    // 進行中ターンへの後続入力は割り込まず末尾へ積み、子は切替後モデルを継承する。
    let spawnLine = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say child-ok"])
    hub.submitHuman("!permission gate-root\n\(spawnLine)")
    let gate = try Support.waitForPermission(in: hub, title: "gate-root", sessionId: "s1")
    hub.submitHuman("!say queued-after")
    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        Support.messages(in: hub, sessionId: "s1").contains("queued-after")
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s1")?.state == .idle
      },
      timeout: Support.timeout,
      "進行中ターンを割り込まず後続入力と子完了が完走する"
    )
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.model, "fake-large", "切替後のモデルを子が継承")
    hub.submitHuman("!config-update fake-small\n!say model-synced")
    pumpMain(
      until: {
        Support.messages(in: hub, sessionId: "s1").contains("model-synced")
          && hub.sessionSnapshot(id: "s1")?.state == .idle
      },
      timeout: Support.timeout,
      "config_option_update がキャッシュへ反映される"
    )
    XCTAssertEqual(registry.cachedModelChoice(for: .claude)?.currentValue, "fake-small")
    XCTAssertTrue(hub.hasUnreadCompletion)
    XCTAssertEqual(unreadEvents.first, true)
  }

  private func assertSlashModelAndCacheSync(
    hub: HarnessHub, registry: HarnessHubRegistry, store: HarnessConversationStore
  ) throws {
    hub.submitHuman("/model")
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .model(let m) = $0 { m.result == .listed } else { false }
      })
    let rejected = try Support.awaitMain { await hub.setModel("nonexistent") }
    guard case .rejected = rejected else { return XCTFail("未知モデルは拒否される: \(rejected)") }
    let switched = try Support.awaitMain { await hub.setModel("fake-large") }
    XCTAssertEqual(switched, .switched("fake-large"))
    XCTAssertEqual(registry.cachedModelChoice(for: .claude)?.currentValue, "fake-large")
    XCTAssertEqual(store.modelChoice(for: .claude)?.currentValue, "fake-large")
  }

  private static func lateSelfPermissionPython(promptFlag: String, outcomePath: String) -> String {
    """
    import json, os, sys
    prompt_flag = \(jsonLiteral(promptFlag))
    outcome_path = \(jsonLiteral(outcomePath))
    pending_prompt_id = None
    def atomic_write(path, text):
      tmp = path + ".tmp"
      with open(tmp, "w") as f:
        f.write(text)
      os.replace(tmp, path)
    for line in sys.stdin:
      msg = json.loads(line)
      method = msg.get("method")
      mid = msg.get("id")
      if method == "initialize":
        print(json.dumps({
          "jsonrpc": "2.0", "id": mid,
          "result": {
            "protocolVersion": 1,
            "agentInfo": {"name": "py-fake", "version": "0.1"},
            "agentCapabilities": {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
          }
        }), flush=True)
      elif method == "session/new":
        print(json.dumps({
          "jsonrpc": "2.0", "id": mid,
          "result": {"sessionId": "s-py", "configOptions": []}
        }), flush=True)
      elif method == "session/prompt":
        pending_prompt_id = mid
        atomic_write(prompt_flag, "1")
      elif method == "session/cancel":
        print(json.dumps({
          "jsonrpc": "2.0", "id": 99, "method": "session/request_permission",
          "params": {
            "sessionId": "s-py",
            "toolCall": {
              "toolCallId": "tc1", "title": "Skill",
              "rawInput": {"server": "orbeharness", "tool": "Skill"}
            },
            "options": [{"optionId": "allow", "name": "Allow", "kind": "allow_once"}]
          }
        }), flush=True)
      elif mid == 99 and "result" in msg:
        atomic_write(outcome_path, json.dumps(msg["result"]))
        if pending_prompt_id is not None:
          print(json.dumps({
            "jsonrpc": "2.0", "id": pending_prompt_id, "result": {"stopReason": "cancelled"}
          }), flush=True)
    """
  }

  static func jsonLiteral(_ value: String) -> String {
    let data = try? JSONSerialization.data(
      withJSONObject: [value], options: [.withoutEscapingSlashes])
    let array = data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "[\"\"]"
    return String(array.dropFirst().dropLast())
  }
}
