import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親 `s1` の別 CLI への親ハンドオフ（`HarnessHub.handoffRoot`）を本物の `orbe-fake-acp`・`orbe-mcp`・
/// オンディスク SQLite 越しに守る。make-before-break の確定・引き継ぎ文脈の 1 回注入・境界ログと
/// `s1.kind` の原子永続化・再起動復元・未実体化時の静かな置換を対象にする。
///
/// 壊れると何が起きるか: 切替後も旧 CLI で動き続ける、引き継ぎ文脈が欠落・再注入される、
/// 再起動や閉じた会話一覧で旧 CLI に戻る、空会話の初回送信で無関係な旧 CLI の接続記録が DB に残る。
@MainActor
final class HarnessParentHandoffEngineTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  /// 実体化済み会話の切替で、新親の `session/new` にだけ引き継ぎ文脈が載り、境界ログと新しい `s1` が
  /// 1 回の同期で DB に残る。閉じた会話一覧は新 CLI を示し、再起動は新 CLI の `session/resume` で再注入しない。
  func testMaterializedHandoffInjectsContextOncePersistsAndRestoresWithNewCLI() throws {
    let dumpPath = TestScratch.caseDir.appendingPathComponent("codex-session.json").path
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--dump-session", dumpPath]])
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, launcher: launcher, store: store))
    }
    hub.submitHuman("!say 引き継ぎ前の応答")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let oldAgentSessionId = hub.rootSession.agentSessionId
    XCTAssertTrue(hub.hasUnreadCompletion)

    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
    }
    XCTAssertEqual(result, .switched(kind: .codex, model: "fake-large"))
    XCTAssertFalse(hub.hasUnreadCompletion, "切替で未読の完了を消費し、完了通知を再発火させない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .codex)
    XCTAssertNotEqual(hub.rootSession.agentSessionId, oldAgentSessionId)

    let dump = try HarnessTestSupport.readJSON(atPath: dumpPath)
    XCTAssertEqual(dump["method"]?.stringValue, "session/new")
    let injected = try XCTUnwrap(HarnessParentHandoffTestSupport.systemPromptText(dump))
    XCTAssertTrue(injected.contains("<<<ORBE_HANDOFF_CONTEXT boundary="))
    XCTAssertTrue(injected.contains("引き継ぎ前の応答"), "直近ターンの応答が引き継がれる")

    let handoff = try XCTUnwrap(HarnessParentHandoffTestSupport.parentHandoffEntries(in: hub).first)
    XCTAssertEqual(handoff.fromKind, .claude)
    XCTAssertEqual(handoff.fromModel, "fake-small")
    XCTAssertEqual(handoff.toKind, .codex)
    XCTAssertEqual(handoff.toModel, "fake-large")
    XCTAssertEqual(handoff.recentTurnCount, 1)

    let saved = try store.loadConversation(id: hub.conversationId)
    XCTAssertEqual(saved.sessions.first?.kind, .codex)
    XCTAssertEqual(saved.sessions.first?.model, "fake-large")
    XCTAssertEqual(saved.sessions.first?.agentSessionId, hub.rootSession.agentSessionId)
    XCTAssertEqual(saved.sessions.first?.entries, hub.entries(forSession: "s1"))

    hub.submitHuman("!say 新親の応答")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("新親の応答"))
    let conversationId = hub.conversationId
    Support.shutdown(hub)
    XCTAssertEqual(try store.listConversations().first?.rootKind, .codex, "閉じた会話一覧は新 CLI を示す")

    try assertResumeUsesNewCLIWithoutReinjection(
      conversationId: conversationId, store: store, launcher: launcher, dumpPath: dumpPath)
  }

  private func assertResumeUsesNewCLIWithoutReinjection(
    conversationId: String,
    store: HarnessConversationStore,
    launcher: @escaping HarnessAdapterLauncher,
    dumpPath: String
  ) throws {
    let reloaded = try store.loadConversation(id: conversationId)
    let resumed = try Support.awaitMain {
      try await HarnessHub.resume(
        saved: reloaded, options: Support.makeResumeOptions(launcher: launcher, store: store))
    }
    defer { Support.shutdown(resumed) }
    XCTAssertEqual(resumed.rootSession.kind, .codex)
    XCTAssertEqual(resumed.sessionSnapshot(id: "s1")?.model, "fake-large")
    let resumeDump = try HarnessTestSupport.readJSON(atPath: dumpPath)
    XCTAssertEqual(resumeDump["method"]?.stringValue, "session/resume")
    XCTAssertEqual(
      resumeDump["params"]?["sessionId"]?.stringValue, reloaded.sessions[0].agentSessionId)
    XCTAssertFalse(
      (HarnessParentHandoffTestSupport.systemPromptText(resumeDump) ?? "")
        .contains("ORBE_HANDOFF_CONTEXT"),
      "再起動復元では引き継ぎ文脈を再注入しない")
  }

  /// 切り替えた後に何も送らずに閉じた会話は、新しい CLI に記録が無いので、引き継ぎ文脈を入れ直した新しいセッションで開く。
  /// 1 回でも送れば、次からは再開する。
  func testAConversationClosedRightAfterAHandoffReopensInANewSession() throws {
    let dumpPath = TestScratch.caseDir.appendingPathComponent("codex-session.json").path
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--dump-session", dumpPath]])
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, launcher: launcher, store: store))
    }
    hub.submitHuman("!say 引き継ぎ前の応答")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    _ = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
    }
    let injected = HarnessParentHandoffTestSupport.systemPromptText(
      try HarnessTestSupport.readJSON(atPath: dumpPath))
    let unsent = hub.rootSession.agentSessionId
    Support.shutdown(hub)

    for (sends, method) in [
      (false, "session/new"), (true, "session/new"), (false, "session/resume"),
    ] {
      let reopened = try Support.awaitMain {
        try await HarnessHub.resume(
          saved: store.loadConversation(id: hub.conversationId),
          options: Support.makeResumeOptions(launcher: launcher, store: store))
      }
      let dump = try HarnessTestSupport.readJSON(atPath: dumpPath)
      XCTAssertEqual(dump["method"]?.stringValue, method)
      let prompt = HarnessParentHandoffTestSupport.systemPromptText(dump)
      XCTAssertEqual(
        prompt.map(Self.withoutNonce),
        method == "session/new" ? injected.map(Self.withoutNonce) : nil)
      XCTAssertEqual(reopened.rootSession.currentModel, "fake-large")
      XCTAssertNotEqual(reopened.rootSession.agentSessionId, unsent)
      if sends {
        reopened.submitHuman("!say 続き")
        Support.waitForOutcomes(in: reopened, atLeast: 2)
      }
      Support.shutdown(reopened)
      XCTAssertEqual(
        try store.loadConversation(id: hub.conversationId).sessions.first?.agentSessionId,
        reopened.rootSession.agentSessionId)
    }
  }

  private static func withoutNonce(_ prompt: String) -> String {
    prompt.replacingOccurrences(of: "[0-9a-f]{32}", with: "", options: .regularExpression)
  }

  /// 未実体化（0 ターン目）の切替は引き継ぎ注入と境界ログを行わず、旧親の初期接続を
  /// 新親の非再開 `.connected` へ置き換える。DB は初回送信まで作らず、初回送信で新 CLI の `s1` として残る。
  func testUnmaterializedHandoffSilentlyReplacesInitialConnectionWithoutLogOrInjection() throws {
    let dumpPath = TestScratch.caseDir.appendingPathComponent("agy-session.json").path
    let launcher = Support.fakeLauncher(argsByKind: [.agy: ["--dump-session", dumpPath]])
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, model: "fake-small", launcher: launcher, store: store))
    }
    defer { Support.shutdown(hub) }
    XCTAssertFalse(hub.entries(forSession: "s1").isEmpty, "旧親は初期接続を持つ")

    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .agy, model: .explicit("fake-large"), origin: .manual)
    }
    XCTAssertEqual(result, .switched(kind: .agy, model: "fake-large"))
    let entries = hub.entries(forSession: "s1")
    XCTAssertEqual(entries.count, 1, "旧親の初期接続は残らない")
    guard case .connected(let info) = entries.first else {
      return XCTFail("新親の .connected だけが残る")
    }
    XCTAssertFalse(info.resumed)
    XCTAssertEqual(info.model, "fake-large")
    XCTAssertNil(
      HarnessParentHandoffTestSupport.systemPromptText(
        try HarnessTestSupport.readJSON(atPath: dumpPath)),
      "空会話には引き継ぎ文脈を注入しない")
    XCTAssertEqual(try store.listConversations(), [], "切替だけでは DB を作らない")

    hub.submitHuman("!say 初回送信")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let saved = try store.loadConversation(id: hub.conversationId)
    XCTAssertEqual(saved.sessions.first?.kind, .agy)
    XCTAssertTrue(HarnessParentHandoffTestSupport.parentHandoffEntries(in: hub).isEmpty)
    guard case .connected(let savedInfo) = saved.sessions.first?.entries.first else {
      return XCTFail("DB の先頭は新親の .connected")
    }
    XCTAssertEqual(savedInfo.model, "fake-large")
  }

  /// 確定直後は旧 CLI の接続が回収中として `isKindInUse` に残り、`waitpid` 完了で外れる。新 CLI が旧 CLI と
  /// 同じ `toolCallId` を再利用しても、旧世代の完了済みツールと照合せず新しいツールとして記録する。
  func testOldCLIStaysInUseUntilReapedAndReusedToolCallIdStartsNewTool() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude))
    }
    defer { Support.shutdown(hub) }
    hub.submitHuman("!running call_1 旧世代のツール\n!say 旧親")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(hub.pendingEntries(forSession: "s1").count, 1, "旧世代のツールが実行中のまま残る")

    let observed = try Support.awaitMain {
      () -> (HarnessParentHandoffResult, Set<HarnessAgentKind>) in
      let result = await hub.handoffRoot(to: .codex)
      return (result, Set(HarnessAgentKind.allCases.filter(hub.isKindInUse)))
    }
    XCTAssertEqual(observed.0, .switched(kind: .codex, model: "fake-small"))
    XCTAssertEqual(observed.1, [.claude, .codex], "確定と同じターンで旧 CLI を回収中に登録する")
    XCTAssertTrue(hub.pendingEntries(forSession: "s1").isEmpty, "旧世代の進行中表示を掃き出す")
    pumpMain(
      until: { !hub.isKindInUse(.claude) }, timeout: Support.timeout, "旧 CLI の回収完了")

    hub.submitHuman("!terminal-delta call_1 新世代のツール out")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    let tools = hub.entries(forSession: "s1").compactMap { entry -> HarnessToolEntry? in
      if case .tool(let tool) = entry, tool.id == "call_1" { return tool }
      return nil
    }
    XCTAssertEqual(tools.map(\.title), ["旧世代のツール", "新世代のツール"])
    XCTAssertEqual(tools.last?.status, .completed)
    XCTAssertFalse(
      hub.entries(forSession: "s1").contains {
        if case .toolContent = $0 { true } else { false }
      }, "新世代のツールを旧ツールの遅延内容として扱わない")
  }
}

/// 親ハンドオフのテストで共有する読み取りヘルパ。
@MainActor
enum HarnessParentHandoffTestSupport {
  static func systemPromptText(_ dump: HarnessJSONValue) -> String? {
    dump["params"]?["systemPrompt"]?["content"]?.arrayValue?.first?["text"]?.stringValue
  }

  static func parentHandoffEntries(in hub: HarnessHub) -> [HarnessParentHandoffEntry] {
    hub.entries(forSession: "s1").compactMap { entry in
      if case .parentHandoff(let handoff) = entry { return handoff }
      return nil
    }
  }
}
