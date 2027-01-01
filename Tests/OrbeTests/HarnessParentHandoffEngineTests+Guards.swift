import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessParentHandoffEngineTests {
  func testInFlightHandoffExcludesOtherSwitchesAndInterruptKeepsOldParent() throws {
    try verifyInFlightHandoffIsExclusiveAndInterruptible(
      launcher: Support.fakeLauncher(argsByKind: [.codex: ["--no-connect"]]))

    let resolution = AsyncGate()
    let base = Support.fakeLauncher()
    try verifyInFlightHandoffIsExclusiveAndInterruptible(launcher: { kind in
      if kind == .codex, await !resolution.wait() { throw CancellationError() }
      return try await base(kind)
    })
    XCTAssertTrue(resolution.wasCancelled, "中断で解決の待機をやめる")
  }

  private func verifyInFlightHandoffIsExclusiveAndInterruptible(
    launcher: @escaping HarnessAdapterLauncher
  ) throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    defer { Support.shutdown(hub) }
    var result: HarnessParentHandoffResult?
    Task { @MainActor in result = await hub.handoffRoot(to: .codex) }
    pumpMain(until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の開始")

    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .connecting)
    XCTAssertEqual(hub.modelSwitchBlocker, .switching)
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .modelSwitching)
    XCTAssertEqual(hub.parentHandoffBlocker, .switching)
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertTrue(hub.isKindInUse(.claude) && hub.isKindInUse(.codex), "旧 CLI と起動中の新 CLI を保護する")
    let rejections = try Support.awaitMain { () -> [String?] in
      let model = await hub.setModel("fake-large", origin: .manual)
      let policy = await hub.setApprovalPolicy(.never)
      let handoff = await hub.handoffRoot(to: .agy)
      return [Self.rejection(model), Self.rejection(policy), Self.rejection(handoff)]
    }
    XCTAssertTrue(rejections.allSatisfy { $0 != nil }, "切替中の別操作はすべて拒否する")
    XCTAssertEqual(rejections.last, HarnessParentHandoffBlocker.switching.message)
    hub.submitHuman("!say 待機した入力")
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say 待機した入力"], "切替中は親ターンを開始しない")

    let recovered = hub.interrupt()
    XCTAssertEqual(recovered.map(\.shown), ["!say 待機した入力"])
    pumpMain(until: { result != nil }, timeout: Support.timeout, "切替の中断")
    XCTAssertEqual(result, .rejected("親 CLI の切り替えを中断しました。"))
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertFalse(hub.isParentHandoffInProgress)
    pumpMain(until: { !hub.isKindInUse(.codex) }, timeout: Support.timeout, "新 CLI の回収")

    hub.submitHuman("!say 旧親で続行")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("旧親で続行"))
  }

  func testBlockersRejectBusyStatesAndSleepingChildrenStayResumableAfterHandoff() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    XCTAssertEqual(
      try handoff(hub, to: .claude), .rejected("親セッションはすでに claude で接続しています。"))

    hub.submitHuman("!say 親の開始\n!hang")
    pumpMain(
      until: { hub.pendingEntries(forSession: "s1").contains(.message(text: "親の開始")) },
      timeout: Support.timeout, "親ターンの開始")
    XCTAssertEqual(try handoff(hub, to: .codex), .appliesNextTurn)
    XCTAssertEqual(hub.rootSession.kind, .claude, "進行中のターンの CLI は替わらない")
    hub.interrupt()
    XCTAssertEqual(
      try Support.awaitMain { await hub.setModel("fake-small", origin: .manual) },
      .appliesNextTurn)
    XCTAssertNil(hub.nextTurnModel, "実行中のモデルを選び直すと取り消す")

    hub.submitHuman(try Self.askUserLine())
    pumpMain(
      until: { hub.inquiries.count == 1 && hub.sessionSnapshot(id: "s1")?.state == .waitingUser },
      timeout: Support.timeout, "問い合わせの到着と親ターンの終了")
    XCTAssertEqual(hub.parentHandoffBlocker, .pendingInquiries)
    hub.interrupt()

    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say 子の結果\n!hang"]))
    pumpMain(
      until: {
        hub.pendingEntries(forSession: "s2").contains(.message(text: "子の結果"))
          && hub.sessionSnapshot(id: "s1")?.state == .waitingChild
      },
      timeout: Support.timeout, "子の稼働と親ターンの終了")
    XCTAssertEqual(
      try handoff(hub, to: .codex),
      .rejected(HarnessParentHandoffBlocker.activeChildrenOrWaits.message))
    hub.interrupt()
    pumpMain(
      until: { hub.parentHandoffBlocker == nil && !hub.isRootTurnActive },
      timeout: Support.timeout, "中断後に休止した子だけが残る")

    XCTAssertEqual(try handoff(hub, to: .codex), .switched(kind: .codex, model: "fake-small"))
    let handoffEntry = try XCTUnwrap(
      HarnessParentHandoffTestSupport.parentHandoffEntries(in: hub).first)
    XCTAssertEqual(handoffEntry.resumableChildren.map(\.id), ["s2"])
    XCTAssertEqual(handoffEntry.resumableChildren.first?.kind, .claude)

    let outcomesBefore = Support.outcomeCount(in: hub)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say 再開した子"]))
    pumpMain(
      until: {
        Support.messages(in: hub, sessionId: "s2").contains("再開した子")
          && Support.outcomeCount(in: hub) >= outcomesBefore + 2
      }, timeout: Support.timeout, "旧親時代の子の再開と報告")
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.kind, .claude, "子の CLI は親の切替に追従しない")
  }

  func testFailedHandoffLeavesParentHistoryAndDatabaseUntouched() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let base = Support.fakeLauncher(argsByKind: [.codex: ["--exit-code", "3"]])
    let launcher: HarnessAdapterLauncher = { kind in
      if kind == .agy { throw HarnessHubError.invalidConversationId("launcher") }
      return try await base(kind)
    }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, launcher: launcher, store: store))
    }
    defer { Support.shutdown(hub) }
    hub.submitHuman("!say 実体化")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let entriesBefore = hub.entries(forSession: "s1")
    let connection = hub.rootSession.connection
    let savedBefore = try store.loadConversation(id: hub.conversationId)

    let results = try Support.awaitMain { () -> [HarnessParentHandoffResult] in
      [
        await hub.handoffRoot(to: .codex, model: .explicit("fake-unknown"), origin: .manual),
        await hub.handoffRoot(to: .codex, model: .explicit(" fake-large"), origin: .manual),
        await hub.handoffRoot(to: .codex),
        await hub.handoffRoot(to: .agy),
      ]
    }
    XCTAssertTrue(results.allSatisfy { Self.rejection($0) != nil }, "\(results)")
    XCTAssertTrue(Self.rejection(results[1])?.hasSuffix("は指定できない形式です。") == true)
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertTrue(hub.rootSession.connection === connection)
    XCTAssertEqual(hub.entries(forSession: "s1"), entriesBefore)
    XCTAssertEqual(try store.loadConversation(id: hub.conversationId), savedBefore)
    pumpMain(
      until: { !hub.isKindInUse(.codex) && !hub.isKindInUse(.agy) }, timeout: Support.timeout,
      "起動に失敗した新 CLI の回収")

    hub.submitHuman("!say 旧親で続行")
    Support.waitForOutcomes(in: hub, atLeast: 2)
  }

  func testHandoffAbandonedByAChangeDuringConnectionIsNotReportedAsInterrupted() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("connect")
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--new-session-gate", gate.path]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    defer { Support.shutdown(hub) }
    var result: HarnessParentHandoffResult?
    Task { @MainActor in result = await hub.handoffRoot(to: .codex) }
    pumpMain(
      until: { hub.rootSession.connectionReplacement?.server != nil }, timeout: Support.timeout,
      "新 CLI への接続の開始")
    hub.approvalPolicyRevision &+= 1
    try Data().write(to: gate)
    pumpMain(until: { result != nil }, timeout: Support.timeout, "切替の破棄")

    XCTAssertEqual(
      result, .rejected("切り替え中に接続の終了や承認ポリシーの変更などがあったため、親 CLI を切り替えられませんでした。"))
    XCTAssertEqual(hub.rootSession.kind, .claude)
  }

  func testCallerCancellationAndShutdownAbandonHandoffWithoutLeftoverProcess() throws {
    let launcher = Support.fakeLauncher(argsByKind: [.codex: ["--no-connect"]])
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude, launcher: launcher))
    }
    var cancelledResult: HarnessParentHandoffResult?
    let caller = Task { @MainActor in cancelledResult = await hub.handoffRoot(to: .codex) }
    pumpMain(until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の開始")
    caller.cancel()
    pumpMain(until: { cancelledResult != nil }, timeout: Support.timeout, "呼び出し元の取消")
    XCTAssertEqual(cancelledResult, .rejected("親 CLI の切り替えを中断しました。"))
    XCTAssertEqual(hub.rootSession.kind, .claude)
    XCTAssertEqual(hub.parentHandoffBlocker, nil)

    var shutdownResult: HarnessParentHandoffResult?
    Task { @MainActor in shutdownResult = await hub.handoffRoot(to: .codex) }
    pumpMain(until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の再開始")
    Support.shutdown(hub)
    pumpMain(until: { shutdownResult != nil }, timeout: Support.timeout, "終了による切替の破棄")
    XCTAssertEqual(shutdownResult, .rejected(HarnessParentHandoffBlocker.closing.message))
    XCTAssertFalse(hub.hasAnyAdapterInUse, "終了後に新旧どちらの CLI も残さない")
  }

  func testOldParentCrashDuringHandoffTriggersFatalShutdown() throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("old-parent.pid").path
    let wrapper = try HarnessEngineTests.makePidWrapperScript(pidFile: pidFile)
    let fake = Support.fakeLauncher(argsByKind: [.codex: ["--no-connect"]])
    let launcher: HarnessAdapterLauncher = { kind in
      guard kind == .claude else { return try await fake(kind) }
      return HarnessAdapterCommand(
        executable: wrapper, arguments: ["--cli-style", "claude"],
        environment: ["PATH": "/usr/bin:/bin"])
    }
    var fatalReason: String?
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, launcher: launcher, onFatal: { fatalReason = $0 }))
    }
    defer { Support.shutdown(hub) }
    let oldParentPid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    var result: HarnessParentHandoffResult?
    Task { @MainActor in result = await hub.handoffRoot(to: .codex) }
    pumpMain(until: { hub.isParentHandoffInProgress }, timeout: Support.timeout, "切替の開始")

    _ = kill(oldParentPid, SIGKILL)
    pumpMain(until: { result != nil }, timeout: Support.timeout, "旧親の終了による切替の破棄")

    XCTAssertNotNil(fatalReason, "旧親の計画外の終了は致命終了へ合流する")
    XCTAssertEqual(result, .rejected(HarnessParentHandoffBlocker.closing.message))
    pumpMain(until: { !hub.hasAnyAdapterInUse }, timeout: Support.timeout, "新旧 CLI の回収")
  }

  private func handoff(
    _ hub: HarnessHub,
    to kind: HarnessAgentKind
  ) throws -> HarnessParentHandoffResult {
    try Support.awaitMain { await hub.handoffRoot(to: kind) }
  }

  private static func askUserLine() throws -> String {
    try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "続けますか", "header": "確認",
            "options": [["label": "はい", "description": "続行"]], "multiSelect": false,
          ]
        ]
      ])
  }

  private static func rejection(_ result: HarnessParentHandoffResult) -> String? {
    if case .rejected(let reason) = result { return reason }
    return nil
  }

  private static func rejection(_ result: HarnessSetModelResult) -> String? {
    if case .rejected(let reason) = result { return reason }
    return nil
  }

  private static func rejection(_ result: HarnessSetApprovalPolicyResult) -> String? {
    if case .rejected(let reason) = result { return reason }
    return nil
  }
}
