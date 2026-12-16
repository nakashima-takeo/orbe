import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行エンジン（`HarnessHub` / `HarnessSession`）の単調時計による完了メタ計測・全 8 ライブフェーズ導出・
/// `activityStartedAt` 連続稼働収束・非表示子孫の軽量差分配信・偽イベント抑止・配送順を守る。
extension HarnessLiveStateTests {
  /// 単調時計差分で `durationMs` を計測し（巻き戻りは 0 クランプ）、モデル原本値を DB へ永続化・再起動復元する。
  func testTurnMetaMonotonicDurationAndRestartPersistence() throws {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(kind: .claude, model: "fake-small", store: store))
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

    let outcomes = hub.entries(forSession: "s1").compactMap { entry -> HarnessTurnMeta? in
      if case .outcome(.completed(_, _, _, let meta)) = entry { return meta }
      return nil
    }
    XCTAssertEqual(outcomes.count, 2)
    XCTAssertEqual(
      outcomes[0], HarnessTurnMeta(kind: .claude, model: "fake-small", durationMs: 2_346))
    XCTAssertEqual(outcomes[1], HarnessTurnMeta(kind: .claude, model: "fake-small", durationMs: 0))

    // DB 再読込後も完了メタが欠落なく復元される。
    let loaded = try store.loadConversation(id: hub.conversationId)
    let restoredOutcomes = loaded.sessions.first?.entries.compactMap { entry -> HarnessTurnMeta? in
      if case .outcome(.completed(_, _, _, let meta)) = entry { return meta }
      return nil
    }
    XCTAssertEqual(restoredOutcomes, outcomes)
  }

  /// 全ライブフェーズ遷移・許可待ち時の非リセット・子待ち連続保持・`.waitingParent`/`.waitingUser`/中断での `nil` 収束・
  /// 予約入力連続ターン境界での時刻リセットを検証する。
  func testLivePhaseDerivationAndActivityStartedAtConvergence() throws {
    let dir = TestScratch.caseDir
    let gate = dir.appendingPathComponent("phase-gate").path
    let script = try makeLiveProgressScript(named: "live_phases.py", gatePath: gate)
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: []))

    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate, contents: Data())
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

    try verifyActivePhasesAndPermissionRetention(
      hub: hub, gate: gate, clock: { clock }, setClock: { clock = $0 })
    try verifyWaitingChildContinuousAndTerminalResets(
      hub: hub, provider: provider, registry: registry)
  }

  /// 非表示子セッションの無変化チャンク（思考・テキスト・端末出力）で `.liveProgressChanged` が発火せず、
  /// ツール切替・フェーズ変化でのみ発火すること、`startTurn`/`endTurn` 偽イベント抑止、および
  /// `.liveProgressChanged` の `.pendingChanged` 先行配信を守る。
  func testHiddenChildDiffSuppressionNoFakeEndTurnAndEventOrdering() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("child-diff-gate").path
    let script = try makeLiveProgressScript(named: "child_diff.py", gatePath: gate)
    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate, contents: Data())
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

    let progressTransitions = childEvents.compactMap { event -> (HarnessLivePhase, String?)? in
      if case .liveProgress(_, let phase, let tool) = event {
        return (phase, tool?.summary)
      }
      return nil
    }
    // 思考3チャンク → ツール1(端末出力3チャンク) → ツール1完了 → メッセージ3チャンク → endTurn(偽イベントなし)。
    XCTAssertEqual(
      progressTransitions.map(\.0),
      [.thinking, .runningTool, .waitingResponse, .streaming],
      "無変化チャンクと endTurn で重複・偽の liveProgressChanged を発火しない")
    XCTAssertEqual(progressTransitions[1].1, "cargo test")

    for (idx, event) in childEvents.enumerated() {
      if case .liveProgress = event {
        XCTAssertTrue(idx + 1 < childEvents.count)
        XCTAssertEqual(
          childEvents[idx + 1], .pending(sessionId: "s2"),
          "liveProgressChanged は pendingChanged より先に配信される")
      }
    }
  }

  private func openHubWithScriptedChild(
    registry: HarnessHubRegistry,
    childScript: String
  ) throws -> HarnessHub {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "scripted", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: [],
        assignment: HarnessRoleAssignment(kind: .claude, model: nil)))
    return try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex,
          launcher: { kind in
            if kind == .codex {
              return HarnessAdapterCommand(
                executable: HarnessTestSupport.fakeACPPath,
                arguments: ["--cli-style", "codex"],
                environment: ["PATH": "/usr/bin:/bin"])
            }
            return HarnessAdapterCommand(
              executable: childScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider))
    }
  }

  // MARK: - Helpers

  private func verifyActivePhasesAndPermissionRetention(
    hub: HarnessHub,
    gate: String,
    clock: () -> Date,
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

    // 予約入力を積んでゲート解放 → 1 ターン目完了後に 2 ターン目が新時刻で連続開始する。
    let t2 = Date(timeIntervalSince1970: 3_000)
    setClock(t2)
    hub.submitHuman("FAST_DONE")
    FileManager.default.createFile(atPath: gate, contents: Data())
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .completed, tool: nil, turnStartedAt: nil),
      "親通常完了後は .completed / turnStartedAt == nil")
    XCTAssertEqual(clock(), t2)
  }

  private func verifyWaitingChildContinuousAndTerminalResets(
    hub: HarnessHub,
    provider: StubHarnessContextProvider,
    registry: HarnessHubRegistry
  ) throws {
    let hub2 = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }
    var clock = Date(timeIntervalSince1970: 4_000)
    hub2.now = { clock }

    // 子が hang 中、親は .waitingChild で連続稼働開始時刻を維持する。
    let hangChild = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say hi\n!hang"])
    hub2.submitHuman(hangChild)
    pumpMain(until: { hub2.sessionSnapshot(id: "s1")?.state == .waitingChild }, "親 waitingChild")
    let parentProgress = try XCTUnwrap(hub2.liveProgress(forSession: "s1"))
    XCTAssertEqual(parentProgress.phase, .waitingChild)
    XCTAssertEqual(parentProgress.turnStartedAt, Date(timeIntervalSince1970: 4_000))

    // 中断で .idle / nil 収束。
    clock = Date(timeIntervalSince1970: 4_500)
    _ = hub2.interrupt()
    pumpMain(until: { hub2.sessionSnapshot(id: "s1")?.state == .cancelled }, "中断完了")
    XCTAssertEqual(
      hub2.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    // AskParent 膠着（.waitingParent）では .idle / turnStartedAt == nil へ収束する。
    let askParent = try Support.toolLine("AskParent", ["question": "help"])
    let startParentWaiter = try Support.toolLine("Agent", ["role": "worker", "prompt": askParent])
    hub2.submitHuman(startParentWaiter)
    pumpMain(until: { !hub2.deadlockedChildIds.isEmpty }, "waitingParent 膠着成立")
    let waitingChildId = try XCTUnwrap(hub2.deadlockedChildIds.first)
    XCTAssertEqual(
      hub2.liveProgress(forSession: waitingChildId),
      HarnessSessionLiveProgress(
        sessionId: waitingChildId, phase: .idle, tool: nil, turnStartedAt: nil))
  }

  private func makeLiveProgressScript(named name: String, gatePath: String) throws -> String {
    let gateLit = HarnessEngineTests.jsonLiteral(gatePath)
    let lines: [String] = [
      "import json, os, sys, time",
      HarnessTestSupport.signalSafeStdinReader,
      "def send(obj): print(json.dumps(obj), flush=True)",
      "def upd(sid, u): send({'jsonrpc':'2.0','method':'session/update','params':{'sessionId':sid,'update':u}})",
      "caps = {'sessionCapabilities':{'resume':{},'systemPrompt':{}}}",
      "init_res = {'protocolVersion':1,'agentInfo':{'name':'live-py','version':'1'},'agentCapabilities':caps}",
      "mo = \(HarnessTestSupport.defaultModeConfigOptionPython)",
      "for line in iter_stdin_lines():",
      "  msg = json.loads(line)",
      "  m, mid = msg.get('method'), msg.get('id')",
      "  if m == 'initialize': send({'jsonrpc':'2.0','id':mid,'result':init_res})",
      "  elif m in ('session/new','session/resume'):",
      "    sid = msg.get('params',{}).get('sessionId','live-s1')",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'sessionId':sid,'configOptions':[mo]}})",
      "  elif m == 'session/prompt':",
      "    sid = msg['params']['sessionId']",
      "    txt = ''.join(b.get('text','') for b in msg['params'].get('prompt',[]))",
      "    if 'GATE_PHASES' in txt:",
      "      upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':'方針を考える'}})",
      "      tc = {'toolCallId':'tc-p','title':'gate-perm','kind':'execute'}",
      "      opt = [{'optionId':'allow','name':'Allow','kind':'allow_once'}]",
      "      send({'jsonrpc':'2.0','id':'p1','method':'session/request_permission',",
      "            'params':{'sessionId':sid,'toolCall':tc,'options':opt}})",
      "      for r in iter_stdin_lines():",
      "        if json.loads(r).get('id') == 'p1': break",
      "      u_r = {'sessionUpdate':'tool_call','toolCallId':'tc-r','title':'README.md',",
      "             'kind':'read','status':'in_progress'}",
      "      upd(sid, u_r)",
      "      while not os.path.exists(\(gateLit)): time.sleep(0.01)",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-r','status':'completed'})",
      "      upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'done1'}})",
      "    elif 'MULTI_CHUNK' in txt:",
      "      for chunk in ('思考1', '思考2', '思考3'):",
      "        upd(sid, {'sessionUpdate':'agent_thought_chunk','content':{'type':'text','text':chunk}})",
      "      u_b = {'sessionUpdate':'tool_call','toolCallId':'tc-b','title':'cargo test',",
      "             'kind':'execute','status':'in_progress'}",
      "      upd(sid, u_b)",
      "      for out in ('line1\\n', 'line2\\n', 'line3\\n'):",
      "        delta = {'terminal_output_delta':{'data':out}}",
      "        upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-b','_meta':delta})",
      "      upd(sid, {'sessionUpdate':'tool_call_update','toolCallId':'tc-b','status':'completed'})",
      "      for chunk in ('回答1', '回答2', '回答3'):",
      "        upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':chunk}})",
      "    else:",
      "      upd(sid, {'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':'ok'}})",
      "    send({'jsonrpc':'2.0','id':mid,'result':{'stopReason':'end_turn'}})",
    ]
    return try HarnessTestSupport.makePythonScript(named: name, body: lines.joined(separator: "\n"))
  }
}
