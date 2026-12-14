import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// u6 で追加したハーネス実行エンジン契約——`titleChanged`（DB 同期後・実変化のみ）、
/// `beginShutdown` / `beginShutdownAll` の同一ターン同期整理、不可逆 `isTerminating`、
/// 同期 `SIGTERM` 安全網・MCP ソケット閉鎖、`hasActiveOrWaitingWork` 集計を守る。
///
/// 壊れると何が起きるか。タイトル通知が欠落または重複発火する。
/// 閉鎖直後の強制終了で未配信報告や閉鎖記録が失われ、アプリ終了で会話が閉鎖扱いになる。
/// `.terminateLater` を経ない終了やハンドシェイク取消で ACP 子プロセスと MCP ソケットが残留する。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 30 秒の自己終了時限を持つ gated SIGTERM ACP スクリプト（任意で MCP ソケットパスと PID も記録）。
  static func makeTimedGatedACPScript(
    named name: String,
    termFlag: String,
    allowExit: String,
    pidFile: String? = nil,
    mcpSocketRecord: String? = nil,
    holdInitializeUntil: String? = nil
  ) throws -> String {
    let mcpPathLit = mcpSocketRecord.map(Self.jsonLiteral) ?? "None"
    let initPathLit = holdInitializeUntil.map(Self.jsonLiteral) ?? "None"
    let pidPathLit = pidFile.map(Self.jsonLiteral) ?? "None"
    let termLit = Self.jsonLiteral(termFlag)
    let allowLit = Self.jsonLiteral(allowExit)
    let lines: [String] = [
      "import json, os, signal, sys, time",
      HarnessTestSupport.signalSafeStdinReader,
      "def write_atomic(path, text):",
      "  with open(path + '.tmp', 'w') as f: f.write(text)",
      "  os.replace(path + '.tmp', path)",
      "def on_term(_sig, _frame):",
      "  write_atomic(\(termLit), '1')",
      "  while not os.path.exists(\(allowLit)): time.sleep(0.01)",
      "  os._exit(0)",
      "signal.signal(signal.SIGTERM, on_term)",
      "pid_path = \(pidPathLit)",
      "if pid_path: write_atomic(pid_path, str(os.getpid()))",
      "mcp_path = \(mcpPathLit)",
      "init_path = \(initPathLit)",
      "caps = {'sessionCapabilities':{'resume':{},'systemPrompt':{}}}",
      "init_res = {'protocolVersion':1,'agentInfo':{'name':'py','version':'1'},'agentCapabilities':caps}",
      "for line in iter_stdin_lines():",
      "  msg = json.loads(line)",
      "  method, mid = msg.get('method'), msg.get('id')",
      "  if method == 'initialize':",
      "    while init_path and not os.path.exists(init_path): time.sleep(0.01)",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':init_res}), flush=True)",
      "  elif method in ('session/new', 'session/resume'):",
      "    if mcp_path:",
      "      for srv in msg.get('params', {}).get('mcpServers', []):",
      "        args = srv.get('args', [])",
      "        if '--relay' in args:",
      "          write_atomic(mcp_path, args[args.index('--relay') + 1])",
      "    sid = msg.get('params', {}).get('sessionId', 's1')",
      "    mo = \(HarnessTestSupport.defaultModeConfigOptionPython)",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':{'sessionId':sid,'configOptions':[mo]}}), flush=True)",
      "  elif method == 'session/set_config_option':",
      "    mo['currentValue'] = msg['params']['value']",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':{'configOptions':[mo]}}), flush=True)",
      "  elif method == 'session/prompt':",
      "    print(json.dumps({'jsonrpc':'2.0','id':mid,'result':{'stopReason':'end_turn'}}), flush=True)",
    ]
    return try HarnessTestSupport.makePythonScript(named: name, body: lines.joined(separator: "\n"))
  }

  /// `titleChanged` は DB 同期後に実変化時のみ発火し、初回 `human` / `skill` 自動命名・`updateTitle` を網羅する。
  func testTitleChangedEmitsOnlyOnRealChangeAfterDatabaseFlush() throws {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(store: store))
    }
    var observed: [(title: String, dbTitle: String?)] = []
    _ = hub.addObserver { event in
      guard case .titleChanged(let next) = event else { return }
      let persisted = try? store.loadConversation(id: hub.conversationId).title
      observed.append((next, persisted))
    }

    // 初回 human 配信で自動命名され、通知時点で DB に同期済み。
    hub.submitHuman("設計方針の相談")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(observed.count, 1)
    XCTAssertEqual(observed[0].title, observed[0].dbTitle)

    // 2 回目配信・同値・空白サニタイズ同値では発火しない。
    hub.submitHuman("追加の質問")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    hub.updateTitle(observed[0].title)
    hub.updateTitle("  \(observed[0].title)  ")
    XCTAssertEqual(observed.count, 1)

    // 実変化する updateTitle は DB 同期後に発火する。
    hub.updateTitle("改題後")
    XCTAssertEqual(observed.count, 2)
    XCTAssertEqual(observed[1].title, "改題後")
    XCTAssertEqual(observed[1].dbTitle, "改題後")

    // closing 中の updateTitle は無視する。
    _ = registry.beginShutdown(conversationId: hub.conversationId)
    hub.updateTitle("終了後")
    XCTAssertEqual(observed.count, 2)

    // 初回 skill 配信でも自動命名が発火する。
    let provider = StubHarnessContextProvider()
    provider.skills["review"] = HarnessSkillDefinition(
      name: "review", directory: TestScratch.caseDir.path, body: "レビューする")
    let skillHub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider, store: store))
    }
    var skillTitles: [String] = []
    _ = skillHub.addObserver { event in
      if case .titleChanged(let next) = event { skillTitles.append(next) }
    }
    skillHub.submitHuman("/review 差分")
    Support.waitForOutcomes(in: skillHub, atLeast: 1)
    XCTAssertEqual(skillTitles.count, 1)
    XCTAssertFalse(skillTitles[0].isEmpty)
  }

  private static func openGatedHub(
    in registry: HarnessHubRegistry, script: String, store: HarnessConversationStore,
    rootPath: String? = nil
  ) throws -> HarnessHub {
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    return try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          workspaceRootPath: rootPath,
          launcher: { _ in
            .init(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          store: store, processTiming: longKill))
    }
  }

  /// `beginShutdown` / `beginShutdownAll` は `await` 前の同一ターンで DB 確定・`.stopping` 遷移を完了し、
  /// 個別閉鎖のみ閉鎖マークを付ける。`markTerminating()` は不可逆で新規起動と `markClosed` を永続遮断する。
  func testBeginShutdownSyncTurnGuaranteeAndIrreversibleTermination() throws {
    let dir = TestScratch.caseDir
    let allow = dir.appendingPathComponent("allow-exit").path
    let scriptA = try Self.makeTimedGatedACPScript(
      named: "gate_a.py", termFlag: dir.appendingPathComponent("term-a").path, allowExit: allow)
    let scriptB = try Self.makeTimedGatedACPScript(
      named: "gate_b.py", termFlag: dir.appendingPathComponent("term-b").path, allowExit: allow)
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    defer { FileManager.default.createFile(atPath: allow, contents: Data()) }

    let hubA = try Self.openGatedHub(
      in: registry, script: scriptA, store: store, rootPath: "/orig-root")
    let hubB = try Self.openGatedHub(in: registry, script: scriptB, store: store)
    hubA.submitHuman("msg-a")
    hubB.submitHuman("msg-b")
    Support.waitForOutcomes(in: hubA, atLeast: 1)
    Support.waitForOutcomes(in: hubB, atLeast: 1)

    // 1. beginShutdown: 返却直後（同一ターン・子未終了）に isClosing / .stopping / DB closure が確定する。
    let waitA = registry.beginShutdown(
      conversationId: hubA.conversationId,
      closure: HarnessConversationClosure(origin: .gesture, title: "A閉鎖"),
      workspaceRootPath: nil)
    XCTAssertNotNil(waitA)
    XCTAssertTrue(hubA.isClosing)
    XCTAssertNil(registry.activeHub(for: hubA.conversationId))
    XCTAssertFalse(registry.hasActiveOrWaitingWork(conversationId: hubA.conversationId))
    XCTAssertTrue(registry.hasAnyLiveEntries)
    let savedA = try store.loadConversation(id: hubA.conversationId)
    XCTAssertEqual(savedA.closure?.title, "A閉鎖")
    XCTAssertEqual(savedA.workspaceRootPath, "/orig-root", "nil 指定時は既存 workspaceRootPath を保持")

    // 2. beginShutdownAll: 同一ターンで hubB を .stopping にしつつ閉鎖マークは付けない（既 .stopping の A も合流）。
    let waitAll = registry.beginShutdownAll()
    XCTAssertTrue(hubB.isClosing)
    XCTAssertNil(try store.loadConversation(id: hubB.conversationId).closure, "一括終了は閉鎖マーク無し")

    // 3. markTerminating() 後の .stopping 残存中・完了後とも markClosed と openNew を永続遮断する。
    registry.markTerminating()
    _ = registry.beginShutdown(
      conversationId: hubB.conversationId,
      closure: HarnessConversationClosure(origin: .gesture, title: "停止中閉鎖"))
    XCTAssertNil(
      try store.loadConversation(id: hubB.conversationId).closure,
      ".stopping 残存中の終了確定下 beginShutdown は markClosed しない")

    FileManager.default.createFile(atPath: allow, contents: Data())
    Support.awaitMainVoid { await waitAll.value }
    XCTAssertTrue(registry.isTerminating)
    XCTAssertTrue(registry.isShuttingDown)
    XCTAssertFalse(registry.hasAnyLiveEntries)

    XCTAssertThrowsError(
      try Support.awaitMain { try await registry.openNew(Support.makeOptions(store: store)) }
    ) { XCTAssertEqual($0 as? HarnessHubError, .registryShuttingDown) }

    _ = registry.beginShutdown(
      conversationId: hubB.conversationId,
      closure: HarnessConversationClosure(origin: .controlAPI, title: "遅着閉鎖"))
    XCTAssertNil(
      try store.loadConversation(id: hubB.conversationId).closure,
      "isTerminating 後の beginShutdown は markClosed しない")
  }

  /// 同期 `SIGTERM` 安全網（`forceImmediateShutdownForExit` とハンドシェイク中取消）が
  /// 子プロセスへ `SIGTERM` を届け MCP ソケットを削除する。
  func testForceImmediateShutdownAndHandshakeCancelDeliverSyncSIGTERMAndCloseMCP() throws {
    let dir = TestScratch.caseDir
    let termLive = dir.appendingPathComponent("term-live").path
    let termHandshake = dir.appendingPathComponent("term-hs").path
    let allow = dir.appendingPathComponent("allow-sync").path
    let pidLivePath = dir.appendingPathComponent("live.pid").path
    let pidHSPath = dir.appendingPathComponent("hs.pid").path
    let mcpSockRecord = dir.appendingPathComponent("mcp.sock.path").path
    let neverInit = dir.appendingPathComponent("never-init").path

    let liveScript = try Self.makeTimedGatedACPScript(
      named: "sync_live.py", termFlag: termLive, allowExit: allow,
      pidFile: pidLivePath, mcpSocketRecord: mcpSockRecord)
    let hsScript = try Self.makeTimedGatedACPScript(
      named: "sync_hs.py", termFlag: termHandshake, allowExit: allow,
      pidFile: pidHSPath, holdInitializeUntil: neverInit)

    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    defer { FileManager.default.createFile(atPath: allow, contents: Data()) }

    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            .init(executable: liveScript, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          store: store, processTiming: longKill))
    }
    let livePid = try HarnessTestSupport.waitForPid(atPath: pidLivePath)
    defer { _ = kill(livePid, SIGKILL) }
    pumpMain(until: { FileManager.default.fileExists(atPath: mcpSockRecord) }, "MCP ソケットパス記録")
    let mcpSocketPath = try String(contentsOfFile: mcpSockRecord, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(FileManager.default.fileExists(atPath: mcpSocketPath), "前提: MCP ソケット存在")

    // ハンドシェイク中接続を起動して Task.cancel() で同期 SIGTERM を確認。
    let hsTask = Task {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: hsScript, arguments: [], timing: longKill),
        events: HarnessTestSupport.makeEvents())
    }
    defer { hsTask.cancel() }
    let hsPid = try HarnessTestSupport.waitForPid(atPath: pidHSPath)
    defer { _ = kill(hsPid, SIGKILL) }
    hsTask.cancel()
    pumpMain(
      until: { FileManager.default.fileExists(atPath: termHandshake) },
      "ハンドシェイク中 cancel で SIGTERM が届く")

    // forceImmediateShutdownForExit で同期 SIGTERM + MCP ソケット即時削除 + isTerminating。
    registry.forceImmediateShutdownForExit()
    XCTAssertTrue(registry.isTerminating)
    XCTAssertTrue(hub.isClosing)
    XCTAssertFalse(FileManager.default.fileExists(atPath: mcpSocketPath), "MCP ソケットが即時削除される")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: termLive) },
      "forceImmediateShutdownForExit で SIGTERM が届く")

    FileManager.default.createFile(atPath: allow, contents: Data())
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(livePid))
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(hsPid))
  }

  /// `hasActiveOrWaitingWork` / `activeOrWaitingConversationCount` が `.starting`・問い合わせ無しの `.working`・
  /// 問い合わせ待ち・`.idle`・`.stopping` を正しく集計する。
  func testHasActiveOrWaitingWorkTracksStartingWorkingInquiryIdleAndStopping() throws {
    let dir = TestScratch.caseDir
    let initRelease = dir.appendingPathComponent("init-release").path
    let termFlag = dir.appendingPathComponent("term-start").path
    let allow = dir.appendingPathComponent("allow-start").path
    let gatedInit = try Self.makeTimedGatedACPScript(
      named: "gated_init.py", termFlag: termFlag, allowExit: allow,
      holdInitializeUntil: initRelease)

    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    defer {
      FileManager.default.createFile(atPath: initRelease, contents: Data())
      FileManager.default.createFile(atPath: allow, contents: Data())
    }

    let startingId = UUID().uuidString
    let openTask = Task { @MainActor in
      try? await registry.openNew(
        Support.makeOptions(
          conversationId: startingId,
          launcher: { _ in
            .init(executable: gatedInit, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          }))
    }
    defer { openTask.cancel() }
    pumpMain(
      until: { registry.openConversationIds.contains(startingId) },
      ".starting 登録完了")
    XCTAssertTrue(registry.hasActiveOrWaitingWork(conversationId: startingId), ".starting は確認対象")
    XCTAssertEqual(registry.activeOrWaitingConversationCount, 1)

    let hub = try Support.awaitMain { try await registry.openNew(Support.makeOptions()) }
    XCTAssertFalse(
      registry.hasActiveOrWaitingWork(conversationId: hub.conversationId), ".idle は対象外")
    XCTAssertEqual(registry.activeOrWaitingConversationCount, 1)

    assertWorkingWithoutInquiries(hub: hub, in: registry, expectedCount: 2)

    let outcomesBefore = Support.outcomeCount(in: hub)
    hub.submitHuman("!permission gate-work")
    let inquiry = try Support.waitForPermission(in: hub, title: "gate-work", sessionId: "s1")
    XCTAssertTrue(
      registry.hasActiveOrWaitingWork(conversationId: hub.conversationId), "問い合わせ待ちは対象")

    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBefore + 1)
    XCTAssertFalse(registry.hasActiveOrWaitingWork(conversationId: hub.conversationId), "完了後は対象外")

    _ = registry.beginShutdown(conversationId: startingId)
    XCTAssertFalse(registry.hasActiveOrWaitingWork(conversationId: startingId), ".stopping は対象外")
    FileManager.default.createFile(atPath: initRelease, contents: Data())
    FileManager.default.createFile(atPath: allow, contents: Data())
    Support.awaitMainVoid { _ = await openTask.value }
  }

  private func assertWorkingWithoutInquiries(
    hub: HarnessHub, in registry: HarnessHubRegistry, expectedCount: Int
  ) {
    var promptStarted = false
    let obsId = hub.addObserver { event in
      if case .pendingChanged = event { promptStarted = true }
    }
    hub.submitHuman("!say ready\n!hang")
    pumpMain(
      until: { promptStarted && hub.sessionSnapshot(id: "s1")?.state == .working },
      "問い合わせ無しの .working 遷移")
    hub.removeObserver(obsId)
    XCTAssertTrue(hub.inquiries.isEmpty, "前提: !inquiries.isEmpty で短絡していない")
    XCTAssertTrue(
      registry.hasActiveOrWaitingWork(conversationId: hub.conversationId), ".working は対象")
    XCTAssertEqual(registry.activeOrWaitingConversationCount, expectedCount)
    _ = hub.interrupt()
    pumpMain(
      until: { hub.sessionSnapshot(id: "s1")?.state != .working },
      "interrupt 後の .working 離脱")
    XCTAssertFalse(
      registry.hasActiveOrWaitingWork(conversationId: hub.conversationId), "中断後は対象外")
  }

  /// `HarnessSessionState.requiresCloseConfirmation` の 10 値分類（稼働・待ち 6 値が true、静止 4 値が false）を守る。
  func testHarnessSessionStateRequiresCloseConfirmationClassification() {
    let required: [HarnessSessionState] = [
      .connecting, .working, .permission, .waitingUser, .waitingParent, .waitingChild,
    ]
    let notRequired: [HarnessSessionState] = [.done, .cancelled, .failed, .idle]
    for state in required {
      XCTAssertTrue(state.requiresCloseConfirmation, "\(state.rawValue) は確認対象")
    }
    for state in notRequired {
      XCTAssertFalse(state.requiresCloseConfirmation, "\(state.rawValue) は確認対象外")
    }
  }
}
