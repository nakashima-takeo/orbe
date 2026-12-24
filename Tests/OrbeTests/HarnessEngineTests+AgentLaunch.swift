import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Agent` の役割なし起動・CLI とモデルの明示指定・ネスト深さ上限の契約。
///
/// 壊れると何が起きるか: 役割を 1 件も作っていない環境で子セッションを起動できない、明示したモデルが選択肢外でも
/// 起動して接続後に失敗する、明示指定の子が DB 往復で自動引き継ぎ対象へ戻る、役割ありの子が役割なしの子へ
/// 作業を委譲できない、深い入れ子で子を無制限に増やせる。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// テストから候補の取得を制御する。
  @MainActor
  private final class ModelProbeControl {
    /// 取得を求められた CLI。
    var requested: [HarnessAgentKind] = []
    /// 取得に成功して候補を持つ CLI。
    var fetched: Set<HarnessAgentKind> = []
    var outcome: HarnessAgentModelProbeOutcome = .available
    var held: CheckedContinuation<Void, Never>?
    var holds = false

    func install(on hub: HarnessHub, models: [String]) {
      hub.agentModelOptionsProvider = { [unowned self] kind, _ in
        guard self.fetched.contains(kind) else { return [] }
        return models.map { .init(value: $0, displayName: $0, displayValue: $0) }
      }
      hub.agentModelOptionsProbe = { [unowned self] kind in
        if self.holds {
          await withCheckedContinuation { self.held = $0 }
        }
        self.requested.append(kind)
        if self.outcome == .available { self.fetched.insert(kind) }
        return self.outcome
      }
    }
  }

  private func agentStartedEntries(_ hub: HarnessHub, _ sessionId: String = "s1")
    -> [HarnessAgentStartedEntry]
  {
    hub.entries(forSession: sessionId).compactMap {
      if case .agentStarted(let entry) = $0 { return entry }
      return nil
    }
  }

  private func agentRejections(_ hub: HarnessHub, _ sessionId: String = "s1")
    -> [(error: String, reason: HarnessToolRejectReason?)]
  {
    hub.entries(forSession: sessionId).compactMap {
      if case .toolRejected(tool: "Agent", let error, let reason) = $0 { return (error, reason) }
      return nil
    }
  }

  private func connectedEntry(_ hub: HarnessHub, _ sessionId: String) -> HarnessConnectedEntry? {
    hub.entries(forSession: sessionId).lazy.compactMap {
      if case .connected(let entry) = $0 { return entry }
      return nil
    }.first
  }

  /// 役割が 1 件も無い環境でも `prompt` だけで役割なしの子を起動し、子は `Agent`・`ListModels` を持ち、
  /// 完了報告は役割名の代わりにセッション ID を先頭に置く。
  func testRolelessChildLaunchesWithoutAnyRole() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say roleless-ok"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertNil(started.role)
    XCTAssertNil(started.roleSource)
    XCTAssertEqual(started.childKind, .claude, "判定材料が無ければ呼び出し元の CLI を継承する")
    XCTAssertFalse(started.assigned)
    XCTAssertFalse(started.autoFallbackDisabled)

    let connected = try XCTUnwrap(connectedEntry(hub, "s2"))
    XCTAssertNil(connected.role)
    XCTAssertTrue(connected.tools.contains("Agent"))
    XCTAssertTrue(connected.tools.contains(HarnessMCPToolRegistry.listModelsToolName))

    let done = try XCTUnwrap(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.first {
        $0.kind == .childDone
      })
    XCTAssertEqual(HarnessMessages.extractLeadingSessionId(from: done.summary), "s2")
  }

  /// `cli`・`model` を明示した子は候補の照合だけで起動し、自動で引き継がない印を DB 往復後も保つ。
  func testExplicitCliAndModelPinChildAcrossDatabaseRoundTrip() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, model: "fake-small", store: store))
    }
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, [:])

    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["cli": "claude", "model": "fake-large", "prompt": "!say pinned"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertEqual(started.childKind, .claude)
    XCTAssertEqual(started.model, "fake-large")
    XCTAssertTrue(started.assigned)
    XCTAssertTrue(started.autoFallbackDisabled)
    XCTAssertEqual(hub.sessionList.first { $0.id == "s2" }?.autoFallbackDisabled, true)

    let saved = try store.loadConversation(id: hub.conversationId)
    let child = try XCTUnwrap(saved.sessions.first { $0.id == "s2" })
    XCTAssertTrue(child.autoFallbackDisabled)
    XCTAssertNil(child.role)
    XCTAssertFalse(try XCTUnwrap(saved.sessions.first { $0.id == "s1" }).autoFallbackDisabled)
    let savedStarted = saved.sessions.first { $0.id == "s1" }?.entries.compactMap {
      if case .agentStarted(let entry) = $0 { return entry }
      return nil
    }
    XCTAssertEqual(savedStarted, [started])
  }

  /// 選択肢に無いモデルの明示は子を作らずに有効な候補を添えて拒否する。
  func testExplicitModelOutsideOptionsIsRejectedWithCandidates() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "claude", "model": "no-such", "prompt": "!say x"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)

    let rejection = try XCTUnwrap(agentRejections(hub).first)
    XCTAssertTrue(rejection.error.contains("fake-large"), rejection.error)
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))
    XCTAssertTrue(agentStartedEntries(hub).isEmpty)
  }

  /// 候補が未取得の CLI は取得してから照合し、取得に失敗したら照合せずに起動しない。
  func testUncachedExplicitModelIsVerifiedByFetchAndFailsClosed() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }
    let control = ModelProbeControl()
    control.install(on: hub, models: ["fake-small", "fake-large"])
    control.outcome = .failed("取得できませんでした。")

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "model": "fake-large", "prompt": "!say x"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    XCTAssertEqual(control.requested, [.codex])
    let rejection = try XCTUnwrap(agentRejections(hub).first)
    XCTAssertTrue(rejection.error.contains("取得できませんでした。"), rejection.error)
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))

    control.outcome = .available
    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "model": "fake-large", "prompt": "!say y"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    let started = try XCTUnwrap(agentStartedEntries(hub).first)
    XCTAssertEqual(started.childKind, .codex)
    XCTAssertEqual(started.model, "fake-large")
    XCTAssertTrue(started.autoFallbackDisabled)
  }

  /// 取得中に中断されたら、取得が終わっても起動せず、中断による拒否として記録する。
  func testInterruptDuringModelFetchDoesNotLaunch() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, model: "fake-small"))
    }
    defer { Support.shutdown(hub) }
    let control = ModelProbeControl()
    control.holds = true
    control.install(on: hub, models: ["fake-large"])

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "codex", "model": "fake-large", "prompt": "!say x"]))
    pumpMain(until: { control.held != nil }, timeout: Support.timeout, "候補の取得が始まる")
    hub.interrupt()
    control.held?.resume()
    control.held = nil
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains { entry in
          if case .toolRejected(tool: "Agent", _, reason: .interrupted) = entry {
            true
          } else {
            false
          }
        }
      },
      timeout: Support.timeout,
      "中断による拒否が記録される"
    )

    XCTAssertNil(hub.sessionSnapshot(id: "s2"))
    XCTAssertTrue(agentStartedEntries(hub).isEmpty)
  }

  /// 役割ありの子も `role` を省いて役割なしの孫を起動し、休止後に `Agent(resume:)` で継続できる。
  func testRoleChildLaunchesAndResumesRolelessGrandchild() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "lead", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let leadPrompt = [
      try Support.toolLine("Agent", ["prompt": "!say grandchild-ok"]),
      "!say lead-done",
    ].joined(separator: "\n")
    hub.submitHuman(try Support.toolLine("Agent", ["role": "lead", "prompt": leadPrompt]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    pumpMain(
      until: { Support.messages(in: hub, sessionId: "s3").contains("grandchild-ok") },
      timeout: Support.timeout, "役割なしの孫が応答する")

    XCTAssertTrue(agentRejections(hub, "s2").isEmpty)
    let grandchild = try XCTUnwrap(hub.sessionList.first { $0.id == "s3" })
    XCTAssertEqual(grandchild.parentId, "s2")
    XCTAssertNil(grandchild.roleIdentity)

    pumpMain(
      until: {
        hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout, "役割ありの子と役割なしの孫が休止する")
    let resumeGrandchild = try Support.toolLine(
      "Agent", ["resume": "s3", "prompt": "!say grandchild-again"])
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": resumeGrandchild]))
    pumpMain(
      until: { Support.messages(in: hub, sessionId: "s3").contains("grandchild-again") },
      timeout: Support.timeout, "役割ありの子が役割なしの孫を継続する")
    XCTAssertTrue(agentRejections(hub, "s2").isEmpty)
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .agentResumed(child: "s3", _, _) = $0 { return true }
        return false
      })
  }

  /// 深さ 9 のセッションまでが子を起動でき、深さ 10 の子には `Agent`・`ListModels` を公開せず、子向けの合成でも
  /// 起動の案内を含めない。
  func testDeepestNestingChildHasNoAgentTool() throws {
    XCTAssertEqual(HarnessSession.maxNestingDepth, 10)
    let provider = StubHarnessContextProvider()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    var prompt = "!say deepest"
    for _ in 1..<HarnessSession.maxNestingDepth {
      prompt = try Support.toolLine("Agent", ["prompt": prompt])
    }
    hub.submitHuman(try Support.toolLine("Agent", ["prompt": prompt]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    for depth in 1...HarnessSession.maxNestingDepth {
      XCTAssertEqual(
        hub.sessionList.first { $0.id == "s\(depth + 1)" }?.parentId, "s\(depth)",
        "深さ \(depth) の親子関係")
    }
    let penultimateTools = try XCTUnwrap(connectedEntry(hub, "s10")).tools
    XCTAssertTrue(penultimateTools.contains("Agent"), "深さ 9 は子を起動できる")
    let deepestTools = try XCTUnwrap(connectedEntry(hub, "s11")).tools
    XCTAssertFalse(deepestTools.contains("Agent"))
    XCTAssertFalse(deepestTools.contains(HarnessMCPToolRegistry.listModelsToolName))
    XCTAssertEqual(provider.composedSessions.last, .child(role: nil, canSpawnAgent: false))
    XCTAssertEqual(
      provider.composedSessions.filter { $0 == .child(role: nil, canSpawnAgent: true) }.count, 9)
  }

  /// 役割なしの子は会話を開き直した後も `Agent(resume:)` で継続できる。
  func testRolelessChildResumesAfterReopen() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(store: store))
    }
    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say first"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    let id = hub.conversationId
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(store: store))
    }
    let before = Support.outcomeCount(in: resumed)
    resumed.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say second"]))
    Support.waitForOutcomes(in: resumed, sessionId: "s1", atLeast: before + 2)

    XCTAssertTrue(agentRejections(resumed).isEmpty)
    XCTAssertTrue(
      resumed.entries(forSession: "s1").contains(
        .agentResumed(child: "s2", childKind: .claude, group: nil)))
    XCTAssertTrue(Support.messages(in: resumed, sessionId: "s2").contains("second"))
  }
}
