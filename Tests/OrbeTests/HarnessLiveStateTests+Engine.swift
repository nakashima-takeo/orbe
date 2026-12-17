import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行エンジン（`HarnessHub` / `HarnessSession`）の単調時計による完了メタ計測（親・子・再開）・
/// 全ライブフェーズ導出・`activityStartedAt` 連続稼働収束とターン境界リセット・
/// 非表示子孫の軽量差分配信・偽イベント抑止・配送順を守る。
extension HarnessLiveStateTests {
  /// 単調時計差分で `durationMs` を計測し（巻き戻りは 0 クランプ）、親・子双方の完了メタを
  /// DB へ永続化・再読込復元し、`openResumed` 直後の完了フェーズ基準同期も満たす。
  func testTurnMetaMonotonicDurationAndRestartPersistence() throws {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: [],
        assignment: HarnessRoleAssignment(kind: .codex, model: nil)))
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude, model: "fake-small", contextProvider: provider, store: store))
    }
    var uptime: TimeInterval = 100.0
    var step = 0
    hub.monotonicNow = {
      step += 1
      return step == 1 ? uptime : uptime + 2.3456
    }

    hub.submitHuman("!say first-meta")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    // 2 ターン目は単調時計の逆行を模擬して 0 クランプを確認。
    step = 0
    uptime = 500.0
    hub.monotonicNow = {
      step += 1
      return step == 1 ? uptime : uptime - 5.0
    }
    hub.submitHuman("!say second-meta")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    // 子セッション完了（reportedTo != nil）経路にも完了メタが記録される。
    var childTick: TimeInterval = 900.0
    hub.monotonicNow = {
      childTick += 0.5
      return childTick
    }
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": "!say child-meta"]))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)

    try verifyTurnMetaPersistenceAndResumedBaseline(
      hub: hub, store: store, registry: registry, provider: provider)
  }

  /// 全ライブフェーズ遷移・許可待ち時の非リセット・予約入力連続ターン境界での時刻リセット・
  /// 子待ち連続保持・`.waitingUser`/`.waitingParent`/`.failed`/中断での `nil` 収束を検証する。
  func testLivePhaseDerivationAndActivityStartedAtConvergence() throws {
    let dir = TestScratch.caseDir
    let gate1 = dir.appendingPathComponent("phase-gate-1").path
    let gate2 = dir.appendingPathComponent("phase-gate-2").path
    let script = try makeLiveProgressScript(
      named: "live_phases.py", gate1Path: gate1, gate2Path: gate2)
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: []))

    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate1, contents: Data())
      FileManager.default.createFile(atPath: gate2, contents: Data())
      Support.shutdownAll(registry)
    }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            HarnessAdapterCommand(
              executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider))
    }

    var clock = Date(timeIntervalSince1970: 1_000)
    hub.now = { clock }

    // 初期静止は .idle / turnStartedAt == nil。
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    try verifyActivePhasesPermissionRetentionAndQueuedTurnReset(
      hub: hub, gate1: gate1, gate2: gate2, setClock: { clock = $0 })
    try verifyWaitingChildContinuousAndTerminalResets(provider: provider, registry: registry)
  }

  /// 非表示子セッションの無変化チャンク（思考・テキスト・端末出力）で `.liveProgressChanged` が発火せず、
  /// フェーズ変化・並列ツール切替でのみ発火すること、`startTurn`/`endTurn` 偽イベント抑止、および
  /// `.liveProgressChanged` の `.pendingChanged` 先行配信を守る。
  func testHiddenChildDiffSuppressionNoFakeEndTurnAndEventOrdering() throws {
    let gate1 = TestScratch.caseDir.appendingPathComponent("child-diff-gate-1").path
    let gate2 = TestScratch.caseDir.appendingPathComponent("child-diff-gate-2").path
    let script = try makeLiveProgressScript(
      named: "child_diff.py", gate1Path: gate1, gate2Path: gate2)
    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate1, contents: Data())
      FileManager.default.createFile(atPath: gate2, contents: Data())
      Support.shutdownAll(registry)
    }
    let hub = try openHubWithScriptedChild(registry: registry, childScript: script)

    enum RecordedEvent: Equatable {
      case liveProgress(sessionId: String, phase: HarnessLivePhase, tool: HarnessLiveToolDetail?)
      case pending(sessionId: String)
    }
    var childEvents: [RecordedEvent] = []
    _ = hub.addObserver { event in
      switch event {
      case .liveProgressChanged(let progress) where progress.sessionId == "s2":
        childEvents.append(
          .liveProgress(
            sessionId: progress.sessionId, phase: progress.phase, tool: progress.tool))
      case .pendingChanged(let sid) where sid == "s2":
        childEvents.append(.pending(sessionId: sid))
      default:
        break
      }
    }

    let startChild = try Support.toolLine("Agent", ["role": "scripted", "prompt": "MULTI_CHUNK"])
    hub.submitHuman(startChild)
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let transitions = childEvents.compactMap { event -> (HarnessLivePhase, String?)? in
      if case .liveProgress(_, let phase, let tool) = event {
        return (phase, tool?.summary)
      }
      return nil
    }
    // 思考3チャンク → ツール1(出力3チャンク) → ツール2並列開始 → ツール2完了(ツール1へ復帰) →
    // ツール1完了 → メッセージ3チャンク → endTurn(偽イベントなし)。
    XCTAssertEqual(
      transitions.map(\.0),
      [.thinking, .runningTool, .runningTool, .runningTool, .waitingResponse, .streaming],
      "無変化チャンクと startTurn/endTurn で重複・偽の liveProgressChanged を発火しない")
    XCTAssertEqual(transitions.map(\.1), [nil, "cargo test", "README.md", "cargo test", nil, nil])

    for (idx, event) in childEvents.enumerated() {
      if case .liveProgress = event {
        XCTAssertTrue(idx + 1 < childEvents.count)
        XCTAssertEqual(
          childEvents[idx + 1], .pending(sessionId: "s2"),
          "liveProgressChanged は pendingChanged より先に配信される")
      }
    }
  }

  // MARK: - Helpers

  private func verifyTurnMetaPersistenceAndResumedBaseline(
    hub: HarnessHub,
    store: HarnessConversationStore,
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider
  ) throws {
    let rootMetas = completedMetas(in: hub.entries(forSession: "s1"))
    XCTAssertEqual(rootMetas.count, 4)
    XCTAssertEqual(
      rootMetas[0], HarnessTurnMeta(kind: .claude, model: "fake-small", durationMs: 2_346))
    XCTAssertEqual(rootMetas[1], HarnessTurnMeta(kind: .claude, model: "fake-small", durationMs: 0))

    let childMetas = completedMetas(in: hub.entries(forSession: "s2"))
    XCTAssertEqual(childMetas.count, 1)
    XCTAssertEqual(childMetas[0]?.kind, .codex)
    XCTAssertEqual(childMetas[0]?.durationMs, 500)

    let convId = hub.conversationId
    // 全セッション停止で DB 同期を確定させた後に再読込・再開（実アプリ再起動と同手順）を検証する。
    Support.shutdownAll(registry)
    let loaded = try store.loadConversation(id: convId)
    XCTAssertEqual(completedMetas(in: loaded.sessions[0].entries), rootMetas)
    XCTAssertEqual(completedMetas(in: loaded.sessions[1].entries), childMetas)

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        saved: loaded,
        options: Support.makeResumeOptions(contextProvider: provider, store: store))
    }
    XCTAssertEqual(
      resumed.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .completed, tool: nil, turnStartedAt: nil))
    XCTAssertEqual(
      resumed.liveProgress(forSession: "s2"),
      HarnessSessionLiveProgress(sessionId: "s2", phase: .completed, tool: nil, turnStartedAt: nil))
  }

  private func completedMetas(in entries: [HarnessEntry]) -> [HarnessTurnMeta?] {
    entries.compactMap { entry -> HarnessTurnMeta?? in
      if case .outcome(.completed(_, _, _, let meta)) = entry { return .some(meta) }
      return nil
    }
  }

  private func verifyActivePhasesPermissionRetentionAndQueuedTurnReset(
    hub: HarnessHub,
    gate1: String,
    gate2: String,
    setClock: (Date) -> Void
  ) throws {
    let t1 = Date(timeIntervalSince1970: 2_000)
    setClock(t1)
    hub.submitHuman("GATE_PHASES")
    pumpMain(
      until: { hub.liveProgress(forSession: "s1")?.phase == .thinking },
      "thinking 到達")
    XCTAssertEqual(hub.liveProgress(forSession: "s1")?.turnStartedAt, t1)
    XCTAssertEqual(hub.liveThoughtExcerpt(forSession: "s1"), "方針を考える")

    let perm = try Support.waitForPermission(in: hub, title: "gate-perm")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil),
      "許可待ち中は .idle / turnStartedAt == nil")

    setClock(Date(timeIntervalSince1970: 2_500))
    try hub.answer(inquiryId: perm.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { hub.liveProgress(forSession: "s1")?.phase == .runningTool },
      "許可後にツール実行中へ到達")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.turnStartedAt, t1,
      "許可待ちを挟んでも元の連続稼働開始時刻を維持する")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.tool,
      HarnessLiveToolDetail(verb: "Read", summary: "README.md"))

    // 予約入力を積んで 1 ターン目を完了 → 2 ターン目稼働中に開始時刻が t2 へリセットされる。
    let t2 = Date(timeIntervalSince1970: 3_000)
    setClock(t2)
    hub.submitHuman("GATE_SECOND")
    FileManager.default.createFile(atPath: gate1, contents: Data())
    pumpMain(
      until: {
        hub.liveProgress(forSession: "s1")?.tool
          == HarnessLiveToolDetail(verb: "Bash", summary: "second-turn")
      },
      "予約入力による 2 ターン目のツール実行へ到達")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.turnStartedAt, t2,
      "待ち空のターン完了直後の連続次ターンは旧時刻を引き継がず新時刻 t2 で開始する")

    FileManager.default.createFile(atPath: gate2, contents: Data())
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .completed, tool: nil, turnStartedAt: nil),
      "親通常完了後は .completed / turnStartedAt == nil")
  }

  private func verifyWaitingChildContinuousAndTerminalResets(
    provider: StubHarnessContextProvider,
    registry: HarnessHubRegistry
  ) throws {
    let hub2 = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }
    var clock = Date(timeIntervalSince1970: 4_000)
    hub2.now = { clock }

    // 子が hang 中、親は .waitingChild で連続稼働開始時刻を維持し、中断で .idle / nil 収束。
    let hangChild = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say hi\n!hang"])
    hub2.submitHuman(hangChild)
    pumpMain(until: { hub2.sessionSnapshot(id: "s1")?.state == .waitingChild }, "親 waitingChild")
    let parentProgress = try XCTUnwrap(hub2.liveProgress(forSession: "s1"))
    XCTAssertEqual(parentProgress.phase, .waitingChild)
    XCTAssertEqual(parentProgress.turnStartedAt, Date(timeIntervalSince1970: 4_000))

    clock = Date(timeIntervalSince1970: 4_500)
    _ = hub2.interrupt()
    pumpMain(until: { hub2.sessionSnapshot(id: "s1")?.state == .cancelled }, "中断完了")
    XCTAssertEqual(
      hub2.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    try verifyWaitingUserFailedAndDeadlockResets(hub: hub2, setClock: { clock = $0 })
  }

  private func verifyWaitingUserFailedAndDeadlockResets(
    hub: HarnessHub,
    setClock: (Date) -> Void
  ) throws {
    // AskUserQuestion 完了後の .waitingUser は非連続扱いで .idle / turnStartedAt == nil へ収束する。
    setClock(Date(timeIntervalSince1970: 5_000))
    let askUser = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "どちらにしますか", "header": "選択",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askUser)
    pumpMain(until: { hub.sessionSnapshot(id: "s1")?.state == .waitingUser }, "親 waitingUser")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil),
      ".waitingUser では .idle / turnStartedAt == nil へ収束する")
    let qId = try XCTUnwrap(hub.currentInquiry?.id)
    let outcomesBeforeAnswer = Support.outcomeCount(in: hub)
    try hub.answer(inquiryId: qId, with: .question(answers: ["A"]))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBeforeAnswer + 1)

    // 親ターン失敗（.failed）も .idle / turnStartedAt == nil へ収束する。
    let outcomesBeforeFail = Support.outcomeCount(in: hub)
    hub.submitHuman("!stop max_tokens")
    Support.waitForOutcomes(in: hub, atLeast: outcomesBeforeFail + 1)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .failed)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    // AskParent 膠着（.waitingParent）では .idle / turnStartedAt == nil へ収束する。
    let askParent = try Support.toolLine("AskParent", ["question": "help"])
    let startParentWaiter = try Support.toolLine("Agent", ["role": "worker", "prompt": askParent])
    hub.submitHuman(startParentWaiter)
    pumpMain(until: { !hub.deadlockedChildIds.isEmpty }, "waitingParent 膠着成立")
    let waitingChildId = try XCTUnwrap(hub.deadlockedChildIds.first)
    XCTAssertEqual(
      hub.liveProgress(forSession: waitingChildId),
      HarnessSessionLiveProgress(
        sessionId: waitingChildId, phase: .idle, tool: nil, turnStartedAt: nil))
  }
}
