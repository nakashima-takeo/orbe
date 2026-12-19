import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// マルチエージェント実行エンジン（`HarnessHubRegistry` / `HarnessHub` / `HarnessSession`）の
/// 親子・孫委譲、自動休止と復元、`heldReports`、組（`group`）、子失敗時サブツリー停止、
/// 問い合わせ・自動許可・モデル切替、3 状態レジストリ、終了・再起動復元、役割所属層固定を
/// 本物の `orbe-fake-acp`・`orbe-mcp`・オンディスク SQLite 越しに守る。
///
/// 壊れると何が起きるか: 子・孫への委譲や組の一括報告が欠落・ハングする、休止子の再開や
/// 役割所属層保護が破れて未信頼役割がすり替わる、許可要求や質問応答が停止する、
/// 親クラッシュや終了時に子プロセスが孤児化したり DB 整合が壊れる。
@MainActor
final class HarnessEngineTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  // MARK: - 協調実行・自動休止・heldReports・組・失敗停止

  /// 親子・孫委譲、役割割当とモデル継承、子・孫のツール露出、`AskParent`（親拒否／子即時配信）、
  /// `Skill` 解決、完了後の自動休止、および `Agent(resume:)` による `session/resume` 復元が通る。
  func testDelegationGrandchildAutoSleepResumeAndAssignmentInheritance() throws {
    let provider = Self.makeDelegationProvider()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["leaf": Support.fake(.codex, "fake-large")])

    hub.submitHuman(try Self.makeDelegationRootPrompt())
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout,
      "親子・孫の委譲と自動休止が完了する"
    )
    let prevSessionId = try assertDelegationSnapshotsAndTools(hub: hub)

    // 休止中の s2 を resume すると同一 agentSessionId で session/resume 復元される。
    hub.submitHuman(
      try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info\n!say resumed"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 4
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout,
      "s2 の resume と再休止が完了する"
    )
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.agentSessionId, prevSessionId)
    let reverseLink =
      "（対: testResumedConversationAllowsRemovedRolePastChildButBlocksResumeAndSourceSwap。"
      + "ここで待たずに成り立たなくなれば相手テストの否定時点も成り立たない）"
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .agentResumed(child: "s2", _, _) = $0 { true } else { false }
      },
      "有効役割の resume で .agentResumed が記録される\(reverseLink)")
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .connected(let info) = $0 { info.resumed } else { false }
      },
      "有効役割の再接続で .connected(resumed: true) が記録される\(reverseLink)")
  }

  /// 子セッション完了時に開始待ち受信箱がある場合は報告を保留（`held: true`）し、
  /// 次ターン完了時に 2 ターン分の最終発言を `"\n\n"` 連結して親へ 1 回報告する。
  func testChildHeldReportsConcatenateWhenNextTurnAlreadyQueued() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let startLine = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission gate-s2\n!say first-part"])
    hub.submitHuman(startLine)
    let gate = try Support.waitForPermission(in: hub, title: "gate-s2", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)

    // s2 実行中に親から resume を積んで s2.hasStartingInbox == true にする。
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say second-part"]))
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains {
          if case .agentResumed(child: "s2", _, _) = $0 { true } else { false }
        }
      },
      timeout: Support.timeout,
      "s2 への resume 投入"
    )

    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)

    let heldExists = hub.entries(forSession: "s2").contains {
      if case .outcome(.completed(waits: [], reportedTo: nil, held: true, meta: _)) = $0 {
        true
      } else {
        false
      }
    }
    XCTAssertTrue(heldExists, "開始待ち受信箱がある完了は held: true で保留される")
    let childDoneShown = Support.deliveredItems(in: hub, sessionId: "s1")
      .flatMap { $0 }
      .filter { $0.kind == .childDone }
      .map(\.shown)
    XCTAssertEqual(childDoneShown.count, 1, "保留報告は最終報告時に 1 回だけ配信される")
    XCTAssertTrue(
      childDoneShown[0].contains("first-part\n\nsecond-part"), "連結結果: \(childDoneShown[0])")
  }

  /// `group` は親ターン終了で確定し、未フラッシュ組への追加（新規起動・`resume` とも）・
  /// 未報告子への組付き `resume` を拒否し、報告済み子の組なし `resume` は既報を保持して時系列で一括配信し、
  /// フラッシュ後は同名再利用できる。
  func testGroupHoldsUntilTurnEndFlushesAllAndHandlesReopenedChildAndErrors() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let root1 = [
      try Support.toolLine("Agent", ["role": "worker", "group": "g1", "prompt": "!say s2-first"]),
      try Support.toolLine(
        "Agent", ["role": "worker", "group": "g1", "prompt": "!permission gate-s3\n!say s3-done"]),
      "!permission gate-s1",
    ].joined(separator: "\n")
    hub.submitHuman(root1)

    let gateS1 = try Support.waitForPermission(in: hub, title: "gate-s1", sessionId: "s1")
    let gateS3 = try Support.waitForPermission(in: hub, title: "gate-s3", sessionId: "s3")
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(.groupHeld(group: "g1", waitingFor: .turnEnd))
      },
      timeout: Support.timeout,
      "親ターン終了前の s2 報告は turnEnd で保留"
    )

    try hub.answer(inquiryId: gateS1.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(
          .groupHeld(group: "g1", waitingFor: .sessions(["s3"])))
      },
      timeout: Support.timeout,
      "親ターン終了で g1 が確定し s3 待ちになる"
    )

    // 確定済み組への新規追加・resume 追加の拒否・未報告子への group 付き resume 拒否・
    // 報告済み子の group なし resume 再開。
    let root2 = [
      try Support.toolLine("Agent", ["role": "worker", "group": "g1", "prompt": "!say blocked"]),
      try Support.toolLine("Agent", ["resume": "s3", "group": "g2", "prompt": "!say blocked"]),
      try Support.toolLine("Agent", ["resume": "s2", "group": "g1", "prompt": "!say blocked"]),
      try Support.toolLine(
        "Agent", ["resume": "s2", "prompt": "!permission gate-s2-b\n!say s2-second"]),
    ].joined(separator: "\n")
    hub.submitHuman(root2)
    let gateS2b = try Support.waitForPermission(in: hub, title: "gate-s2-b", sessionId: "s2")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    try hub.answer(inquiryId: gateS3.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        hub.entries(forSession: "s1").contains(
          .groupHeld(group: "g1", waitingFor: .sessions(["s2"])))
      },
      timeout: Support.timeout,
      "s3 完了後も再待機中の s2 を待つ"
    )

    try hub.answer(inquiryId: gateS2b.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    try assertGroupDeliveredAndReusable(hub: hub)
  }

  /// 初回接続に失敗した子は DB へ保存されず `Agent(resume:)` も拒否される。
  /// 併せて `resume` と排他の引数（`role`/`cli`/`skill`）の併用と孫への直接 `resume` を拒否する。
  func testInitialConnectFailureChildNotPersistedAndRejectsResumeAndInvalidArgs() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "broken", source: .user)
      )
    )
    provider.registerRole(
      .init(identity: .init(name: "lead", source: .user), allowedRoles: ["leaf"]))
    provider.registerRole(.init(identity: .init(name: "leaf", source: .user)))

    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--exit-code", "1"]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, launcher: launcher, contextProvider: provider, store: store)
      )
    }
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["broken": Support.fake(.codex)])

    hub.submitHuman(try Support.toolLine("Agent", ["role": "broken", "prompt": "!say never"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let saved = try store.loadConversation(id: hub.conversationId)
    XCTAssertEqual(saved.sessions.map(\.id), ["s1"], "初回接続失敗子は DB に保存しない")
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed
      }
    )

    // 孫 s4 を持つ子 s3 を起動してから、各種不正 Agent 呼び出しを拒否させる。
    let leadPrompt = try Support.toolLine("Agent", ["role": "leaf", "prompt": "!say leaf-ok"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "lead", "prompt": leadPrompt]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)

    let invalidCalls = [
      try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say retry"]),
      try Support.toolLine("Agent", ["role": "lead", "resume": "s3", "prompt": "x"]),
      try Support.toolLine("Agent", ["resume": "s3", "cli": "codex", "prompt": "x"]),
      try Support.toolLine("Agent", ["resume": "s3", "skill": "any", "prompt": "x"]),
      try Support.toolLine("Agent", ["resume": "s4", "prompt": "x"]),
    ].joined(separator: "\n")
    hub.submitHuman(invalidCalls)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 5)

    let rejectedCount = hub.entries(forSession: "s1").filter {
      if case .toolRejected(tool: "Agent", _, _) = $0 { true } else { false }
    }.count
    XCTAssertEqual(rejectedCount, 5)
  }

  /// 子セッション失敗時は配下サブツリー（問い合わせ・孫ターン・待ち）を局所停止して親へ 1 回だけ
  /// `childFailed` を報告し、対照的に親セッション失敗時は `.child` 待ちを保持する。
  func testChildFailureQuiescesSubtreeAndReportsOnceWhileRootFailureKeepsWaits() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(identity: .init(name: "lead", source: .user), allowedRoles: ["leaf"]))
    provider.registerRole(.init(identity: .init(name: "leaf", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["leaf": Support.fake(.codex, "fake-large")])

    let leafPrompt = "!permission gate-leaf\n!say leaf-should-stop"
    let leadPrompt = [
      try Support.toolLine("Agent", ["role": "leaf", "prompt": leafPrompt]),
      "!permission gate-lead",
      "!stop refusal",
    ].joined(separator: "\n")
    hub.submitHuman(try Support.toolLine("Agent", ["role": "lead", "prompt": leadPrompt]))

    let gateLead = try Support.waitForPermission(in: hub, title: "gate-lead", sessionId: "s2")
    _ = try Support.waitForPermission(in: hub, title: "gate-leaf", sessionId: "s3")
    try hub.answer(inquiryId: gateLead.id, with: .permission(optionId: "allow"))

    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.inquiries.isEmpty
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout,
      "子失敗でサブツリー停止と 1 回の childFailed 報告が完了する"
    )
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.state, .failed)
    let failedReports = Support.deliveredItems(in: hub, sessionId: "s1")
      .flatMap { $0 }
      .filter { $0.kind == .childFailed }
    XCTAssertEqual(failedReports.count, 1)

    // 親 s1 の失敗は報告先が無いため子待ちを保持する。
    let rootFail = [
      try Support.toolLine("Agent", ["role": "leaf", "prompt": "!permission gate-s4\n!say ok"]),
      "!stop refusal",
    ].joined(separator: "\n")
    hub.submitHuman(rootFail)
    let gateS4 = try Support.waitForPermission(in: hub, title: "gate-s4", sessionId: "s4")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.waits, [.child("s4")])
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .waitingChild)
    XCTAssertFalse(hub.hasUnreadCompletion, "子待ちありの親失敗は未読完了を立てない")
    try hub.answer(inquiryId: gateS4.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
  }
}

extension HarnessEngineTests {
  fileprivate static func makeDelegationProvider() -> StubHarnessContextProvider {
    let provider = StubHarnessContextProvider()
    provider.skills["review"] = .init(name: "review", directory: "/skills/review", body: "手順本文")
    provider.registerRole(
      .init(
        identity: .init(name: "lead", source: .user),
        allowedSkills: ["review"],
        allowedRoles: ["leaf"]
      ))
    provider.registerRole(
      .init(
        identity: .init(name: "leaf", source: .repository)
      ))
    return provider
  }

  fileprivate static func makeDelegationRootPrompt() throws -> String {
    let leafReply = try Support.toolLine("Agent", ["resume": "s3", "prompt": "!say leaf-done"])
    let leafPrompt = [
      "!tool-list",
      "!session-info",
      try Support.toolLine("AskParent", ["question": leafReply]),
    ].joined(separator: "\n")
    let leadPrompt = [
      try Support.toolLine("Skill", ["skill": "review", "args": "--quick"]),
      try Support.toolLine("Skill", ["skill": "missing"]),
      try Support.toolLine("Agent", ["role": "leaf", "prompt": leafPrompt]),
    ].joined(separator: "\n")
    return [
      try Support.toolLine("AskParent", ["question": "from-root"]),
      try Support.toolLine("Agent", ["role": "lead", "prompt": leadPrompt]),
    ].joined(separator: "\n")
  }

  fileprivate func assertDelegationSnapshotsAndTools(hub: HarnessHub) throws -> String {
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .toolRejected(tool: "AskParent", _, _) = $0 { true } else { false }
      })
    let s2Snap = try XCTUnwrap(hub.sessionSnapshot(id: "s2"))
    let s3Snap = try XCTUnwrap(hub.sessionSnapshot(id: "s3"))
    XCTAssertEqual(s2Snap.kind, .claude)
    XCTAssertEqual(s2Snap.model, "fake-small")
    XCTAssertEqual(s2Snap.state, .done)
    XCTAssertEqual(s3Snap.kind, .codex)
    XCTAssertEqual(s3Snap.model, "fake-large")
    XCTAssertEqual(s3Snap.roleSource, .repository)
    XCTAssertEqual(s3Snap.state, .done)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s2").contains("/skills/review"))
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .toolRejected(tool: "Skill", _, reason: .skillUnavailable) = $0 {
          true
        } else {
          false
        }
      })
    let leafMsg = Support.messages(in: hub, sessionId: "s3")
    XCTAssertTrue(leafMsg.contains("tools: AskParent,AskUserQuestion"), "許可が空の Skill/Agent は未登録")
    return try XCTUnwrap(s2Snap.agentSessionId)
  }

  fileprivate func assertGroupDeliveredAndReusable(hub: HarnessHub) throws {
    let s1Entries = hub.entries(forSession: "s1")
    let rejectedErrors = s1Entries.compactMap { entry -> String? in
      if case .toolRejected(tool: "Agent", let error, _) = entry { error } else { nil }
    }
    XCTAssertEqual(
      rejectedErrors,
      [
        HarnessMessages.groupClosedError(name: "g1", pending: ["s3"]),
        HarnessMessages.childStillWaitingGroupError(childId: "s3"),
        HarnessMessages.groupClosedError(name: "g1", pending: ["s3"]),
      ])
    XCTAssertTrue(s1Entries.contains(.groupDelivered(group: "g1", children: ["s2", "s3"])))
    let batch = try XCTUnwrap(
      Support.deliveredItems(in: hub, sessionId: "s1").first { $0.count == 3 })
    XCTAssertEqual(batch.map(\.kind), [.childDone, .childDone, .childDone])
    XCTAssertTrue(batch[0].shown.contains("s2-first"))
    XCTAssertTrue(batch[1].shown.contains("s3-done"))
    XCTAssertTrue(batch[2].shown.contains("s2-second"))

    let askPrompt = try Support.toolLine("AskParent", ["question": "urgent"])
    hub.submitHuman(
      try Support.toolLine("Agent", ["role": "worker", "group": "g1", "prompt": askPrompt]))
    pumpMain(
      until: {
        Support.deliveredItems(in: hub, sessionId: "s1")
          .flatMap { $0 }
          .contains { $0.kind == .childQuestion && $0.shown == "urgent" }
      },
      timeout: Support.timeout,
      "フラッシュ後の同名組再利用と AskParent 即時配信"
    )
  }
}
