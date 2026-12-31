import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testReconnectFailureExcludesPreviousFinalMessage() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      .init(identity: .init(name: "worker", source: .user)))
    let failCodex = LockedBox(false)
    let launcher: HarnessAdapterLauncher = { kind in
      if kind == .codex, failCodex.get() {
        return HarnessAdapterCommand(
          executable: HarnessTestSupport.fakeACPPath,
          arguments: ["--cli-style", "codex", "--exit-code", "1", "--stderr", "resume-boom"],
          environment: ["PATH": "/usr/bin:/bin"])
      }
      return HarnessAdapterCommand(
        executable: HarnessTestSupport.fakeACPPath,
        arguments: ["--cli-style", kind.rawValue],
        environment: ["PATH": "/usr/bin:/bin"])
    }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(launcher: launcher, contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    Support.prioritize(hub, Support.fake(.codex))

    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say old-secret"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout)

    failCodex.set(true)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say next"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
    let failed = try XCTUnwrap(
      Support.deliveredItems(in: hub, sessionId: "s1")
        .flatMap { $0 }
        .first { $0.kind == .childFailed })
    XCTAssertFalse(failed.shown.contains("old-secret"), "前回ターンの最終発言が混入しない")
  }

  func testInterruptCancelsReconnectingChildDedupsCancelAndPreservesUserAnswerOnFailure() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      .init(identity: .init(name: "worker", source: .user)))
    let reconnectPidFile = TestScratch.caseDir.appendingPathComponent("reconnect-child.pid").path
    let reconnectWrap = try Self.makePidWrapperScript(
      pidFile: reconnectPidFile, named: "reconnect_wrapper.py")
    let hangCodex = LockedBox(false)
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let launcher: HarnessAdapterLauncher = { kind in
      guard kind == .codex else {
        return HarnessAdapterCommand(
          executable: HarnessTestSupport.fakeACPPath,
          arguments: ["--cli-style", kind.rawValue],
          environment: ["PATH": "/usr/bin:/bin"])
      }
      if hangCodex.get() {
        return HarnessAdapterCommand(
          executable: reconnectWrap,
          arguments: ["--cli-style", "codex", "--no-connect"],
          environment: ["PATH": "/usr/bin:/bin"])
      }
      return HarnessAdapterCommand(
        executable: HarnessTestSupport.fakeACPPath,
        arguments: ["--cli-style", "codex"],
        environment: ["PATH": "/usr/bin:/bin"])
    }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: launcher, contextProvider: provider, store: store))
    }
    defer { Support.shutdown(hub) }
    Support.prioritize(hub, Support.fake(.codex))

    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say ready"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout)

    hangCodex.set(true)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say stalled"]))
    let reconnectPid = try HarnessTestSupport.waitForPid(atPath: reconnectPidFile)
    defer { _ = kill(reconnectPid, SIGKILL) }
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.state, .connecting)
    _ = hub.interrupt()
    XCTAssertNotEqual(hub.sessionSnapshot(id: "s2")?.state, .connecting)
    XCTAssertTrue(
      HarnessTestSupport.waitForProcessExit(reconnectPid), "キャンセルされた再接続子プロセスが回収される")
    XCTAssertFalse(
      hub.entries(forSession: "s2").contains {
        if case .connected(let info) = $0 { info.resumed } else { false }
      }, "キャンセルされた再接続で .connected(resumed: true) を残さない")

    try assertReconnectFailurePreservesUserAnswer(provider: provider, store: store)
    try assertConsecutiveInterruptsSendSingleCancel()
  }

  private func assertReconnectFailurePreservesUserAnswer(
    provider: StubHarnessContextProvider,
    store: HarnessConversationStore
  ) throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("wait-child.pid").path
    let wrap = try Self.makePidWrapperScript(pidFile: pidFile)
    let failCodex = LockedBox(false)
    let launcher: HarnessAdapterLauncher = { kind in
      guard kind == .codex else {
        return .init(
          executable: HarnessTestSupport.fakeACPPath, arguments: ["--cli-style", kind.rawValue],
          environment: ["PATH": "/usr/bin:/bin"])
      }
      return failCodex.get()
        ? .init(
          executable: HarnessTestSupport.fakeACPPath,
          arguments: ["--cli-style", "codex", "--exit-code", "1"],
          environment: ["PATH": "/usr/bin:/bin"])
        : .init(
          executable: wrap, arguments: ["--cli-style", "codex"],
          environment: ["PATH": "/usr/bin:/bin"])
    }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: launcher, contextProvider: provider, store: store))
    }
    defer { Support.shutdown(hub) }
    Support.prioritize(hub, Support.fake(.codex))
    let q: [String: Any] = [
      "question": "q", "header": "h",
      "options": [["label": "A", "description": "d"]], "multiSelect": false,
    ]
    let askLine = try Support.toolLine("AskUserQuestion", ["questions": [q]])
    hub.submitHuman(try Support.toolLine("Agent", ["agent": "worker", "prompt": askLine]))
    pumpMain(
      until: { hub.inquiries.count == 1 && hub.sessionSnapshot(id: "s2")?.state == .waitingUser },
      timeout: Support.timeout)
    let qId = try XCTUnwrap(hub.inquiries.first?.id)
    _ = kill(try HarnessTestSupport.waitForPid(atPath: pidFile), SIGKILL)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false }, timeout: Support.timeout)
    failCodex.set(true)
    try hub.answer(inquiryId: qId, with: .question(answers: ["A"]))
    pumpMain(
      until: {
        Support.deliveredItems(in: hub, sessionId: "s1")
          .flatMap { $0 }.contains { $0.kind == .childFailed }
      },
      timeout: Support.timeout, "再接続失敗が親へ childFailed 報告される")
    let convId = hub.conversationId
    Support.shutdown(hub)
    let s2Entries = try XCTUnwrap(
      store.loadConversation(id: convId).sessions.first { $0.id == "s2" }?.entries)
    XCTAssertTrue(
      s2Entries.contains {
        if case .undelivered(let items) = $0 {
          items.contains { $0.kind == .userAnswer }
        } else {
          false
        }
      }, "既存子の再接続失敗時は非制御受信箱 (.userAnswer) を保持する")
  }

  func testOpenCancellationReapsProcessAndRejectsInvalidSavedOrMismatchedAgentIdentity() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let pidFile = TestScratch.caseDir.appendingPathComponent("open-cancel.pid").path
    let wrapper = try Self.makePidWrapperScript(pidFile: pidFile)
    let cancelId = UUID().uuidString
    var openError: Error?
    let task = Task { @MainActor in
      do {
        _ = try await registry.openNew(
          Support.makeOptions(
            conversationId: cancelId,
            launcher: { _ in .init(executable: wrapper, arguments: ["--no-connect"]) }))
      } catch { openError = error }
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    defer { _ = kill(pid, SIGKILL) }
    task.cancel()
    pumpMain(until: { openError != nil }, timeout: Support.timeout, "キャンセルで openNew が返る")
    XCTAssertTrue(openError is CancellationError)
    XCTAssertTrue(HarnessTestSupport.isProcessGone(pid), "復帰時点で子プロセスが回収済み")
    XCTAssertFalse(registry.openConversationIds.contains(cancelId), ".starting 登録が解除される")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    assertInvalidSavedConversationsRejected(registry: registry, now: now)
    try assertMismatchedResumeAgentIdentityRejected(registry: registry, now: now)
  }

  private func assertInvalidSavedConversationsRejected(
    registry: HarnessHubRegistry, now: Date
  ) {
    let root = HarnessSavedSession(
      id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
      model: nil, agentSessionId: "a1", entries: [])
    let childSelf = HarnessSavedSession(
      id: "s2", seq: 2, kind: .claude, parentId: "s2", agent: "w", agentSource: .user,
      model: nil, agentSessionId: "a2", entries: [])
    let childHi = HarnessSavedSession(
      id: "s2", seq: 3, kind: .claude, parentId: "s1", agent: "w", agentSource: .user,
      model: nil, agentSessionId: "a2", entries: [])
    let childLo = HarnessSavedSession(
      id: "s3", seq: 2, kind: .claude, parentId: "s1", agent: "w", agentSource: .user,
      model: nil, agentSessionId: "a3", entries: [])
    for sessions in [[root, childSelf], [root, childHi, childLo]] {
      let bad = HarnessSavedConversation(
        id: UUID().uuidString, cwd: TestScratch.caseDir.path,
        workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
        title: "bad", createdAt: now, updatedAt: now, closure: nil, sessions: sessions)
      XCTAssertThrowsError(
        try Support.awaitMain {
          try await registry.openResumed(saved: bad, options: Support.makeResumeOptions())
        }
      ) { error in
        guard case HarnessHubError.invalidSavedConversation = error else {
          return XCTFail("invalidSavedConversation を期待: \(error)")
        }
      }
    }
  }

  func testResumeClearClosureRetriesAfterInitialSyncFailure() throws {
    guard case .opened(let opened) = HarnessConversationPersistence.open() else {
      return XCTFail("初期オープンに失敗")
    }
    let store = HarnessConversationStore(opening: .opened(opened))
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let id = UUID().uuidString
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: TestScratch.caseDir.path,
          workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
          title: "retry", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: nil, agentSessionId: "a1", startSeq: 0, newEntries: [])
          ])))
    XCTAssertTrue(store.markClosed(id: id, closure: .init(closedAt: now, origin: .gesture)))

    try opened.database.db.run(
      """
      CREATE TRIGGER block_clear_closure BEFORE UPDATE OF closed_at ON conversations
      BEGIN SELECT RAISE(ABORT, 'block-once'); END;
      """,
      [])
    let hub = try Support.awaitMain {
      try await registry.openResumed(conversationId: id, options: Support.makeResumeOptions())
    }
    XCTAssertNotNil(try store.loadConversation(id: id).closure, "初回同期失敗時は閉鎖が残る")

    try opened.database.db.run("DROP TRIGGER block_clear_closure", [])
    hub.submitHuman("!say retry-ok")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNil(try store.loadConversation(id: id).closure, "次回同期成功で閉鎖が解除される")
  }

  private func assertConsecutiveInterruptsSendSingleCancel() throws {
    let promptFlag = TestScratch.caseDir.appendingPathComponent("dedup-prompt.flag").path
    let cancelCountPath = TestScratch.caseDir.appendingPathComponent("dedup-cancel.log").path
    let allowDone = TestScratch.caseDir.appendingPathComponent("dedup-done.flag").path
    defer { _ = try? Data("1".utf8).write(to: URL(fileURLWithPath: allowDone)) }
    let script = try HarnessTestSupport.makePythonScript(
      named: "dedup_cancel.py",
      body: """
        import json, os, sys, threading, time
        pending, prompt_count = [None], 0
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            mo = \(HarnessTestSupport.defaultModeConfigOptionPython)
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":[mo]}}), flush=True)
          elif m == "session/prompt":
            prompt_count += 1
            if prompt_count == 1:
              pending[0] = mid
              tmp = \(Self.jsonLiteral(promptFlag)) + ".tmp"
              with open(tmp, "w") as f: f.write("1")
              os.replace(tmp, \(Self.jsonLiteral(promptFlag)))
            else:
              print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}}), flush=True)
          elif m == "session/cancel":
            with open(\(Self.jsonLiteral(cancelCountPath)), "a") as f: f.write("c\\n")
            def finish(pid):
              while not os.path.exists(\(Self.jsonLiteral(allowDone))): time.sleep(0.01)
              print(json.dumps({"jsonrpc":"2.0","id":pid,"result":{"stopReason":"cancelled"}}), flush=True)
            if pending[0] is not None:
              pid = pending[0]; pending[0] = None
              threading.Thread(target=finish, args=(pid,), daemon=True).start()
        """)
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          launcher: { _ in HarnessAdapterCommand(executable: script) }, cancelGrace: 10))
    }
    defer { Support.shutdown(hub) }
    hub.submitHuman("hold")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: promptFlag) }, timeout: Support.timeout)
    _ = hub.interrupt()
    _ = hub.interrupt()
    pumpMain(
      until: {
        (try? String(contentsOfFile: cancelCountPath, encoding: .utf8))?.hasPrefix("c\n") == true
      }, timeout: Support.timeout)
    try Data("1".utf8).write(to: URL(fileURLWithPath: allowDone))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman("barrier")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      try String(contentsOfFile: cancelCountPath, encoding: .utf8), "c\n",
      "連続 interrupt() でも session/cancel は 1 回のみ送信される")
  }

  private func assertMismatchedResumeAgentIdentityRejected(
    registry: HarnessHubRegistry, now: Date
  ) throws {
    final class MismatchProvider: HarnessContextProvider {
      func isTrusted(_ target: HarnessRepositoryTarget) -> Bool { true }
      func resolveSkill(name: String) -> HarnessSkillResolution {
        .unavailable(reason: "none")
      }
      func resolveAgentForStart(name: String, skillName: String?) -> HarnessStartAgentResolution {
        .agentUnavailable(reason: "none")
      }
      func resolveAgentForResume(_ agent: HarnessAgentIdentity) -> HarnessAgentResolution {
        .available(.init(identity: .init(name: agent.name, source: .user)))
      }
      func composeSystemPrompt(
        kind: HarnessAgentKind, session: HarnessPromptSessionContext
      ) -> String { "" }
    }
    let saved = HarnessSavedConversation(
      id: UUID().uuidString, cwd: TestScratch.caseDir.path,
      workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
      title: "mismatch", createdAt: now, updatedAt: now, closure: nil,
      sessions: [
        .init(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: nil, agentSessionId: "a1", entries: []),
        .init(
          id: "s2", seq: 2, kind: .claude, parentId: "s1", agent: "worker",
          agentSource: .repository,
          model: nil, agentSessionId: "a2", entries: []),
      ])
    let hub = try Support.awaitMain {
      try await registry.openResumed(
        saved: saved, options: Support.makeResumeOptions(contextProvider: MismatchProvider()))
    }
    defer { Support.awaitMainVoid { await registry.shutdown(conversationId: saved.id) } }
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say swap"]))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .toolRejected(tool: "Agent", _, reason: .agentUnavailable) = $0 {
          true
        } else {
          false
        }
      }, "resolveAgentForResume が別 source の identity を返したら拒否する")
  }
}
