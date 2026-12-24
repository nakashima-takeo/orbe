import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 親に付けた役割と自動引き継ぎの抑止が、子と同じく働き、会話を開き直しても保たれることを守る。
///
/// 壊れると何が起きるか: CLI・モデルを固定したジョブの会話が、利用枠の尽きた CLI で同じ入力の開始を繰り返して
/// 応答しなくなる、または利用者に知らせずに別の CLI へ移る。役割を付けた会話が、CLI の切替や再起動の後に、
/// 役割の指示なしや、別の所属層の指示で動く。
extension HarnessAutoFallbackEngineTests {
  private static let worker = HarnessRoleIdentity(name: "worker", source: .repository)

  /// 自動引き継ぎを抑止した親は、固定した CLI・モデルの枠が尽きていれば、入力ごとに 1 回だけ理由を残して止まり、
  /// 入力を返す。別の候補が使えても移らず、回復も待たない。枠が戻った後の入力で、同じ CLI のまま続ける。
  func testPinnedRootStopsOncePerInputUntilItsQuotaRecovers() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(model: "fake-small", autoFallbackDisabled: true))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude), Support.fake(.codex)])
    world.install(on: hub)
    var recovered: [String] = []
    hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.shown) }
    }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    world.exhaust(.claude)
    let blocked = ["!say 止まる入力 1", "!say 止まる入力 2"]
    for (index, input) in blocked.enumerated() {
      hub.submitHuman(input)
      pumpMain(
        until: { recovered.count == index + 1 }, timeout: Support.timeout, "\(input) が戻る")
    }
    hub.handleFallbackPolicyChange(.usage(.codex))
    XCTAssertNotNil(hub.rootExhaustedStopBanner, "移り先にしない候補が使えても、停止の通知を消さない")
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)), cwd: hub.cwd,
      hostView: HarnessTabHostView(), binding: .fresh())
    body.attachHub(hub)
    let banner = try XCTUnwrap(HarnessStreamModel(body: body).liveFallbackBanner)
    let shown = banner.message.resolve(with: LocalizationStore(language: .ja), now: Date())
    XCTAssertTrue(shown.hasPrefix("指定したモデルが"), "試していない候補が使えないとは示さない: \(shown)")

    world.recover(.claude)
    hub.handleFallbackPolicyChange(.usage(.claude))
    XCTAssertNil(hub.rootExhaustedStopBanner)
    hub.submitHuman("!say 続き")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(recovered, blocked)
    let stops = Probe.exhaustedLogs(hub)
    XCTAssertEqual(stops.map(\.mode), [.stopped, .stopped], "止まるのは入力ごとに 1 回だけ")
    for stop in stops {
      XCTAssertEqual(stop.detail.candidates.map(\.kind), [.claude])
      guard case .quotaExhausted(poolLabel: "5h", _) = stop.detail.candidates.first?.reason else {
        return XCTFail("使えなかった理由を残す: \(stop.detail)")
      }
    }
    XCTAssertEqual(Probe.deliveredCount(hub), 2, "止まった入力は CLI へ送らない")
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertTrue(world.timers.isEmpty, "回復を待たないので再確認を予約しない")
  }

  /// 自動引き継ぎを抑止した親は、ターンの途中で枠が尽きても別の候補へ移らず、そのターンを失敗で終える。
  func testPinnedRootFailsTurnInsteadOfHandingOffMidTurn() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(model: "fake-small", autoFallbackDisabled: true))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude), Support.fake(.codex)])
    world.install(on: hub)

    hub.submitHuman("!prompt-error -32003 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    guard case .failed = Probe.outcomes(hub).last else {
      return XCTFail("ターンを失敗で終える: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }

  /// 役割を持つ親は、枠が尽きると全体の優先順ではなく役割の優先順で次の CLI へ移る。役割の指示は、最初の接続・
  /// 移った先・開き直した後のどの CLI にも届く。
  func testRootWithRoleFollowsRolePriorityAndKeepsItsInstructions() throws {
    let claudeDump = TestScratch.caseDir.appendingPathComponent("claude-session.json").path
    let codexDump = TestScratch.caseDir.appendingPathComponent("codex-session.json").path
    let launcher = Support.fakeLauncher(argsByKind: [
      .claude: ["--dump-session", claudeDump], .codex: ["--dump-session", codexDump],
    ])
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    let role = HarnessRoleDefinition(identity: Self.worker, instructions: "役割の指示")
    provider.registerRole(role)
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          model: "fake-small", role: role, launcher: launcher, contextProvider: provider))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude), Support.fake(.agy)])
    world.roleChains = ["worker": [Support.fake(.claude), Support.fake(.codex)]]
    world.install(on: hub)
    try assertSystemPrompt(atPath: claudeDump, contains: "役割の指示", method: "session/new")
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    world.exhaust(.claude)
    hub.submitHuman("!say 2 回目")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    try assertSystemPrompt(atPath: codexDump, contains: "役割の指示", method: "session/new")

    let id = hub.conversationId
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
    _ = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id,
        options: Support.makeResumeOptions(launcher: launcher, contextProvider: provider))
    }
    try assertSystemPrompt(atPath: codexDump, contains: "役割の指示", method: "session/resume")
  }

  /// CLI だけを指定したジョブの会話は、直近に選んだモデルが無くなっていても既定のモデルで始まり、開き直した後も、
  /// ジョブの会話のまま同じ役割と自動引き継ぎの抑止で動く。
  func testJobRootKeepsOriginRoleAndPinAfterReopen() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    let role = HarnessRoleDefinition(identity: Self.worker, instructions: "役割の指示")
    provider.registerRole(role)
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          model: "retired", initialModelMode: .fallbackToCurrent, origin: .job, role: role,
          autoFallbackDisabled: true, contextProvider: provider))
    }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let id = hub.conversationId
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    let reopened = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(contextProvider: provider))
    }
    XCTAssertEqual(reopened.origin, .job)
    XCTAssertEqual(provider.composedSessions.last, .root(role: role))
    let world = HarnessFallbackWorld(chain: [])
    world.roleChains = ["worker": [Support.fake(.claude), Support.fake(.codex)]]
    world.install(on: reopened)
    world.exhaust(.claude)
    reopened.submitHuman("!say 2 回目")
    pumpMain(
      until: { !Probe.exhaustedLogs(reopened).isEmpty }, timeout: Support.timeout, "枠切れの停止")
    XCTAssertEqual(Probe.exhaustedLogs(reopened).map(\.mode), [.stopped])
    XCTAssertEqual(reopened.rootSession.kind, .claude, "開き直した後も、別の候補へ移らない")
  }

  /// 親の役割が使えなくなった会話は、同じ名前の役割が別の所属層にあっても、開き直しを拒否される。
  func testReopeningRejectsRootWhoseRoleIsUnavailable() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    let role = HarnessRoleDefinition(identity: Self.worker, instructions: "役割の指示")
    provider.registerRole(role)
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(role: role, contextProvider: provider))
    }
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let id = hub.conversationId
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    provider.removeRole(Self.worker)
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openResumed(
          conversationId: id, options: Support.makeResumeOptions(contextProvider: provider))
      }
    ) { error in
      guard case HarnessHubError.roleUnavailable = error else {
        return XCTFail("役割が使えないことを理由に拒否する: \(error)")
      }
    }
  }

  private func assertSystemPrompt(
    atPath path: String, contains text: String, method: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let dump = try HarnessTestSupport.readJSON(atPath: path)
    XCTAssertEqual(dump["method"]?.stringValue, method, file: file, line: line)
    let prompt = HarnessParentHandoffTestSupport.systemPromptText(dump) ?? ""
    XCTAssertTrue(prompt.contains(text), "\(method): \(prompt)", file: file, line: line)
  }
}
