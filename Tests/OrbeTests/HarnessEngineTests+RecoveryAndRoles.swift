import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 一括中断・再起動復元・異常終了補完、および削除・無効化・層変更された役割を持つ過去子の扱いの検証。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  // MARK: - 一括中断・再起動復元・異常終了補完

  /// `interrupt()` が未配信入力を回収して待ちを中断し、`shutdown()` 後の再起動復元で
  /// ID 採番と `undelivered → notice → 次回入力` 順が維持され、`SIGKILL` 相当の DB からは
  /// 親接続成功後にのみ `cancelled(exit)` 補完と閉鎖解除が反映される。
  func testInterruptAndShutdownRestartRecoveryIncludingAbruptCrash() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))

    let ask = try Support.toolLine(
      "AskUserQuestion",
      ["questions": [["question": "q", "header": "h", "options": [], "multiSelect": false]]]
    )
    let id = try runInterruptAndShutdownWithHeldGroup(
      registry: registry, provider: provider, askLine: ask)

    // 親接続失敗時は閉鎖解除も補完書込も行われない。
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openResumed(
          conversationId: id,
          options: Support.makeResumeOptions(
            launcher: Support.fakeLauncher(defaultArgs: ["--exit-code", "1"]),
            contextProvider: provider
          ))
      })
    XCTAssertNotNil(try store.loadConversation(id: id).closure, "親接続失敗で閉鎖解除しない")

    // 親接続成功後に復元され、採番衝突なく s4 / q2 が振られ、配信順が保たれる。
    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(contextProvider: provider))
    }
    XCTAssertNil(try store.loadConversation(id: id).closure)
    XCTAssertFalse(resumed.hasUnreadCompletion)
    let spawnS4 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say s4"])
    resumed.submitHuman("!echo\n\(ask)\n\(spawnS4)")
    pumpMain(
      until: {
        resumed.inquiries.contains { $0.id == "q2" } && resumed.sessionSnapshot(id: "s4") != nil
      },
      timeout: Support.timeout,
      "復元後の採番が s4 / q2 として引き継がれる"
    )
    let lastBatch = try XCTUnwrap(
      Support.deliveredItems(in: resumed, sessionId: "s1").first {
        $0.contains { $0.kind == .childDone } && $0.contains { $0.kind == .notice }
      })
    XCTAssertEqual(lastBatch.map(\.kind), [.childDone, .notice, .human])
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    try assertAbruptCrashRecovery(store: store, registry: registry)
  }

  // MARK: - 削除・無効化・層変更された役割の過去子

  /// 削除・層変更された役割を持つ過去子を含む会話でも親の再開と過去ログ閲覧は成功し、
  /// 同名別層（`.user`）へのすり替え `Agent(resume:)` と休止子の自動再接続を拒否する。
  func testResumedConversationAllowsRemovedRolePastChildButBlocksResumeAndSourceSwap() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    let provider = StubHarnessContextProvider()
    provider.skills["allowed"] = .init(name: "allowed", directory: "/s", body: "b")
    let repoWorker = HarnessRoleIdentity(name: "worker", source: .repository)
    provider.registerRole(.init(identity: repoWorker, allowedSkills: ["allowed"]))

    let id = try seedPastChildAndAssertStartRejects(registry: registry, provider: provider)

    // リポジトリ層役割を削除し、同名のユーザー層役割だけを有効化して再開する。
    provider.removeRole(repoWorker)
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(contextProvider: provider))
    }
    XCTAssertTrue(Support.messages(in: resumed, sessionId: "s2").contains("past-log"))
    let beforeResumeCount = resumed.entries(forSession: "s1").count
    resumed.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say swap"]))
    Support.waitForOutcomes(in: resumed, sessionId: "s1", atLeast: 3)
    let afterResumeEntries = resumed.entries(forSession: "s1").dropFirst(beforeResumeCount)
    XCTAssertTrue(
      afterResumeEntries.contains {
        if case .toolRejected(tool: "Agent", _, reason: .roleUnavailable) = $0 {
          true
        } else {
          false
        }
      },
      "信頼取消された repository 役割を同名 user 役割へすり替えて resume させない"
    )
    XCTAssertFalse(
      afterResumeEntries.contains {
        if case .agentResumed(child: "s2", _, _) = $0 { true } else { false }
      },
      "すり替え resume が受理されない（対: testDelegationGrandchildAutoSleepResumeAndAssignmentInheritance）"
    )
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    try assertWaitingChildReconnectRejectsRemovedRole(
      conversationId: id, registry: registry, provider: provider)
  }

  private func runInterruptAndShutdownWithHeldGroup(
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider,
    askLine: String
  ) throws -> String {
    let id = UUID().uuidString
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, contextProvider: provider))
    }
    hub.submitHuman("\(askLine)\n!permission gate-int")
    _ = try Support.waitForPermission(in: hub, title: "gate-int", sessionId: "s1")
    hub.submitHuman("queued-human")
    let recovered = hub.interrupt()
    XCTAssertEqual(recovered.map(\.shown), ["queued-human"])
    XCTAssertTrue(hub.inquiries.isEmpty)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .cancelled(cause: .interrupt, let waits) = $0 {
          waits == [.user("q1")]
        } else {
          false
        }
      })

    let groupStart = [
      try Support.toolLine(
        "Agent", ["role": "worker", "group": "g", "prompt": "!say report-body"]),
      try Support.toolLine("Agent", ["role": "worker", "group": "g", "prompt": "!hang"]),
    ].joined(separator: "\n")
    hub.submitHuman(groupStart)
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(
          .groupHeld(group: "g", waitingFor: .sessions(["s3"])))
      },
      timeout: Support.timeout
    )
    Support.awaitMainVoid {
      await registry.shutdown(conversationId: id, closure: .init(origin: .gesture))
    }
    return id
  }

  private func seedPastChildAndAssertStartRejects(
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider
  ) throws -> String {
    let id = UUID().uuidString
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: id, contextProvider: provider))
    }
    let badRoleAndSkill = [
      try Support.toolLine("Agent", ["role": "unknown", "prompt": "x"]),
      try Support.toolLine("Agent", ["role": "worker", "skill": "forbidden", "prompt": "x"]),
      try Support.toolLine("Agent", ["role": "worker", "prompt": "!say past-log"]),
    ].joined(separator: "\n")
    hub.submitHuman(badRoleAndSkill)
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout
    )
    let rejects = hub.entries(forSession: "s1").compactMap { entry -> HarnessToolRejectReason? in
      if case .toolRejected(_, _, let reason) = entry { return reason }
      return nil
    }
    XCTAssertEqual(rejects, [.roleUnavailable, .roleSkillUnavailable])
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }
    return id
  }

  private func assertWaitingChildReconnectRejectsRemovedRole(
    conversationId id: String,
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider
  ) throws {
    let s3PidFile = TestScratch.caseDir.appendingPathComponent("s3-wait.pid").path
    let exitable = HarnessRoleIdentity(name: "waiter", source: .user)
    provider.registerRole(.init(identity: exitable))
    let waiterScript = try Self.makePidWrapperScript(pidFile: s3PidFile)
    let reopened = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id,
        options: Support.makeResumeOptions(
          launcher: { kind in
            kind == .codex
              ? HarnessAdapterCommand(
                executable: waiterScript, arguments: ["--cli-style", "codex"])
              : try Support.fakeLauncher()(kind)
          },
          contextProvider: provider
        ))
    }
    let askPrompt = try Support.toolLine(
      "AskUserQuestion",
      ["questions": [["question": "q", "header": "h", "options": [], "multiSelect": false]]]
    )
    Support.assignRoles(reopened, ["waiter": Support.fake(.codex)])
    reopened.submitHuman(try Support.toolLine("Agent", ["role": "waiter", "prompt": askPrompt]))
    pumpMain(
      until: { reopened.inquiries.contains { $0.sessionId == "s3" } }, timeout: Support.timeout)
    let qId = try XCTUnwrap(reopened.inquiries.first { $0.sessionId == "s3" }?.id)
    let s3Pid = try XCTUnwrap(HarnessTestSupport.waitForPid(atPath: s3PidFile))
    Support.waitForOutcomes(in: reopened, sessionId: "s3", atLeast: 1)
    _ = kill(s3Pid, SIGKILL)
    pumpMain(
      until: { reopened.sessionSnapshot(id: "s3")?.isConnected == false },
      timeout: Support.timeout,
      "待機中 s3 の予期せぬ終了後に waits を保ったまま解放される"
    )
    XCTAssertEqual(reopened.sessionSnapshot(id: "s3")?.state, .waitingUser)
    provider.removeRole(exitable)
    let beforeAnswerCount = reopened.entries(forSession: "s1").count
    try reopened.answer(inquiryId: qId, with: .question(answers: ["ok"]))
    pumpMain(
      until: {
        reopened.entries(forSession: "s1").dropFirst(beforeAnswerCount).contains { entry in
          if case .delivered(let items) = entry {
            return items.contains { $0.kind == .childFailed }
          }
          return false
        }
      },
      timeout: Support.timeout,
      "休止中の役割無効化は再接続時に拒否され親へ childFailed 報告される"
    )
    XCTAssertFalse(
      reopened.entries(forSession: "s3").contains {
        if case .connected(let info) = $0 { info.resumed } else { false }
      },
      "無効化役割で再接続が成立しない（対: testDelegationGrandchildAutoSleepResumeAndAssignmentInheritance）"
    )
  }

  static func makePidWrapperScript(
    pidFile: String,
    named name: String = "waiter_wrapper.py"
  ) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: name,
      body: """
        import os, sys
        path = \(jsonLiteral(pidFile))
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
          f.write(str(os.getpid()))
        os.replace(tmp, path)
        os.execv(\(jsonLiteral(HarnessTestSupport.fakeACPPath)), ["orbe-fake-acp"] + sys.argv[1:])
        """
    )
  }

  private func assertAbruptCrashRecovery(
    store: HarnessConversationStore,
    registry: HarnessHubRegistry
  ) throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let id = UUID().uuidString
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: TestScratch.caseDir.path,
          workspaceId: Support.defaultWorkspaceId,
          workspaceRootPath: TestScratch.caseDir.path, title: "abrupt",
          createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: nil, agentSessionId: "a1", startSeq: 0,
              newEntries: [
                .outcome(.completed(waits: [.child("s2")], reportedTo: nil, held: false)),
                .delivered(items: [.init(kind: .human, summary: "s", shown: "hi")]),
              ]
            ),
            .init(
              id: "s2", seq: 2, kind: .claude, parentId: "s1", role: "worker", roleSource: .user,
              model: nil, agentSessionId: "a2", startSeq: 0,
              newEntries: [.outcome(.failed(reason: "boom", waits: [.user("q9")]))]
            ),
            .init(
              id: "s3", seq: 3, kind: .claude, parentId: "s1", role: "worker", roleSource: .user,
              model: nil, agentSessionId: "a3", startSeq: 0,
              newEntries: [
                .outcome(.completed(waits: [.parent], reportedTo: nil, held: false)),
                .undelivered(items: [
                  .init(kind: .notice, summary: "n", shown: "n", text: "n")
                ]),
              ]
            ),
          ]
        )))
    let resumed = try Support.awaitMain {
      try await registry.openResumed(conversationId: id, options: Support.makeResumeOptions())
    }
    defer { Support.awaitMainVoid { await registry.shutdown(conversationId: id) } }
    XCTAssertTrue(
      resumed.entries(forSession: "s1").contains(.cancelled(cause: .exit, waits: [])),
      "ターン途中の異常終了は前ターンの waits を誤引用せず waits: [] で補完する"
    )
    XCTAssertTrue(
      resumed.entries(forSession: "s2").contains(.cancelled(cause: .exit, waits: [.user("q9")])),
      "非空 waits の failed 境界は waits を引き継いで補完する（対: 同関数内 s3 の .undelivered 抑止）"
    )
    XCTAssertFalse(
      resumed.entries(forSession: "s3").contains {
        if case .cancelled(cause: .exit, _) = $0 { true } else { false }
      },
      "最終境界後に .undelivered がある場合は .cancelled(exit) を補完しない（対: 同関数内 s2）"
    )
  }
}
