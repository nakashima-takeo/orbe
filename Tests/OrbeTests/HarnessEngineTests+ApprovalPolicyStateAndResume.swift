import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 承認ポリシーの切替ブロッカー 4 分類・通知順序契約（#9）と、
/// 保存済み会話再開時の安全側自動降格と fail-closed（#32）を守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `approvalPolicySwitchBlocker` 全 4 分類、および切替中 `prepareShutdown()`・
  /// 拒否・親異常終了時の `isApprovalPolicySwitching` と `.sessionsChanged` 契約を検証する。
  func testApprovalPolicySwitchBlockerAllFourCasesAndSessionsChangedContract() throws {
    try verifyAllFourBlockersAndPrepareShutdownContract()
    try verifyRejectedSwitchEmitsFalseBeforeSingleSessionsChanged()
    try verifyRootUnexpectedExitEmitsFalseOnFinalSessionsChanged()
  }

  /// 保存済み会話の親再開（`session/resume`）では適用不可時に安全側へ自動降格（`never`→`auto`→`ask`、
  /// `auto`→`ask`、DB 更新・`.fallback` 履歴記録）し、全安全側不可時・新規会話・休眠子は fail-closed で降格しない。
  func testSavedConversationResumeAutoDowngradesToSafePolicyAndFailsClosedOtherwise() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "w", source: .user), instructions: "w"))

    let convChainId = try seedSavedNeverConversation(store: store, provider: provider)
    try verifyNeverToAutoThenAskDowngradeAndChildNoDowngrade(
      convId: convChainId, store: store, provider: provider)

    let convTwoStepId = try seedSavedNeverConversation(store: store, provider: provider)
    try verifyTwoStepNeverToAskAllFailClosedAndNewConversationNoDowngrade(
      convId: convTwoStepId, store: store, provider: provider)
  }

  // MARK: - #9 Helpers

  private func verifyAllFourBlockersAndPrepareShutdownContract() throws {
    let dir = TestScratch.caseDir
    let modeIn = dir.appendingPathComponent("b9-mode.in").path
    let modeGo = dir.appendingPathComponent("b9-mode.go").path
    let modelIn = dir.appendingPathComponent("b9-model.in").path
    let modelGo = dir.appendingPathComponent("b9-model.go").path
    let cmd = try makeApprovalStubCommand(
      named: "b9_root",
      config: ApprovalStubConfig(
        gateMode: "bypassPermissions", gateEnteredPath: modeIn, gateReleasePath: modeGo,
        gateModelEnteredPath: modelIn, gateModelReleasePath: modelGo))

    let hub = try HarnessHub.makeNew(
      Support.makeOptions(approvalPolicy: .ask, launcher: { _ in cmd }))
    defer {
      try? touchFlag(atPath: modeGo)
      try? touchFlag(atPath: modelGo)
      Support.shutdown(hub)
    }

    // 1. .notReady → nil
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .notReady)
    try Support.awaitMain { try await hub.startRootSession() }
    XCTAssertNil(hub.approvalPolicySwitchBlocker)

    // 2. .modelSwitching
    var modelRes: HarnessSetModelResult?
    Task { @MainActor in modelRes = await hub.setModel("fake-large", origin: .manual) }
    pumpMain(until: { FileManager.default.fileExists(atPath: modelIn) && hub.isModelSwitching })
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .modelSwitching)
    try touchFlag(atPath: modelGo)
    pumpMain(until: { modelRes == .switched("fake-large") }, timeout: Support.timeout)
    XCTAssertNil(hub.approvalPolicySwitchBlocker)

    // 3. .switching → 切替中の prepareShutdown() で即 .closing・isApprovalPolicySwitching == false
    var observedDuringShutdown: [Bool] = []
    _ = hub.addObserver { [weak hub] event in
      if case .sessionsChanged = event, let hub {
        observedDuringShutdown.append(hub.isApprovalPolicySwitching)
      }
    }
    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: modeIn) && hub.isApprovalPolicySwitching },
      timeout: Support.timeout)
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .switching)

    observedDuringShutdown.removeAll()
    hub.prepareShutdown()
    XCTAssertFalse(hub.isApprovalPolicySwitching, "prepareShutdown 同期直後に切替中フラグが落ちる")
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .closing)
    XCTAssertEqual(
      observedDuringShutdown, [false],
      "prepareShutdown の .sessionsChanged 通知時点で isApprovalPolicySwitching == false")
    try touchFlag(atPath: modeGo)
    pumpMain(until: { switchRes != nil }, timeout: Support.timeout)
  }

  private func verifyRejectedSwitchEmitsFalseBeforeSingleSessionsChanged() throws {
    let cmd = try makeApprovalStubCommand(
      named: "b9_reject", config: ApprovalStubConfig(rejectModes: ["bypassPermissions"]))
    let hub = try openHub(Support.makeOptions(approvalPolicy: .ask, launcher: { _ in cmd }))
    defer { Support.shutdown(hub) }

    var switchingOnNotify: [Bool] = []
    _ = hub.addObserver { [weak hub] event in
      if case .sessionsChanged = event, let hub {
        switchingOnNotify.append(hub.isApprovalPolicySwitching)
      }
    }
    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("拒否されるべき: \(res)") }
    XCTAssertEqual(
      switchingOnNotify, [true, false],
      "開始時の true と拒否完了時の false の各 1 回のみ通知され、true のままの二重通知にならない")
  }

  private func verifyRootUnexpectedExitEmitsFalseOnFinalSessionsChanged() throws {
    let cmd = try makeApprovalStubCommand(
      named: "b9_crash", config: ApprovalStubConfig(crashOnGateMode: "bypassPermissions"))
    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { _ in cmd }, onFatal: { fatalReason = $0 }))
    defer { Support.shutdown(hub) }

    var switchingOnNotify: [Bool] = []
    _ = hub.addObserver { [weak hub] event in
      if case .sessionsChanged = event, let hub {
        switchingOnNotify.append(hub.isApprovalPolicySwitching)
      }
    }
    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("親終了時は rejected: \(res)") }
    pumpMain(until: { fatalReason != nil }, timeout: Support.timeout)
    XCTAssertFalse(hub.isApprovalPolicySwitching)
    XCTAssertEqual(
      switchingOnNotify.last, false,
      "親異常終了時の最終 .sessionsChanged 時点で isApprovalPolicySwitching == false")
  }

  // MARK: - #32 Helpers

  private func seedSavedNeverConversation(
    store: HarnessConversationStore,
    provider: StubHarnessContextProvider
  ) throws -> String {
    let registry = HarnessHubRegistry(store: store)
    Support.assignRoles(registry, ["w": Support.fake(.codex)])
    let convId = UUID().uuidString
    let rootCmd = try makeApprovalStubCommand(
      named: "r32_seed_root_\(convId.prefix(6))", config: .init())
    let childCmd = try makeApprovalStubCommand(
      named: "r32_seed_child_\(convId.prefix(6))",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write"))
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          conversationId: convId, kind: .claude, approvalPolicy: .never,
          launcher: { $0 == .claude ? rootCmd : childCmd },
          contextProvider: provider, store: store))
    }
    hub.submitHuman("spawn:w:info")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    Support.shutdownAll(registry)
    XCTAssertEqual(try store.loadConversation(id: convId).approvalPolicy, .never)
    return convId
  }

  private func verifyNeverToAutoThenAskDowngradeAndChildNoDowngrade(
    convId: String,
    store: HarnessConversationStore,
    provider: StubHarnessContextProvider
  ) throws {
    let childPromptLog = TestScratch.caseDir.appendingPathComponent("r32-child-prompt.log").path
    let autoOnlyRoot = try makeApprovalStubCommand(
      named: "r32_auto_root",
      config: ApprovalStubConfig(modes: ["default", "auto", "acceptEdits"], initialMode: "default"))
    // 休眠子 s2 は .auto 候補（"agent"）を持たず、安全側降格もされないため再開失敗になる。
    let limitedChild = try makeApprovalStubCommand(
      named: "r32_limited_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write"], initialMode: "workspace-write", promptLogPath: childPromptLog))

    let reg1 = HarnessHubRegistry(store: store)

    Support.assignRoles(reg1, ["w": Support.fake(.codex)])
    let saved1 = try store.loadConversation(id: convId)
    let resumed1 = try Support.awaitMain {
      try await reg1.openResumed(
        saved: saved1,
        options: Support.makeResumeOptions(
          launcher: { $0 == .claude ? autoOnlyRoot : limitedChild },
          contextProvider: provider, store: store))
    }
    XCTAssertEqual(resumed1.approvalPolicy, .auto, "never 不可環境では安全側 auto へ降格して再開する")
    XCTAssertEqual(try store.loadConversation(id: convId).approvalPolicy, .auto, "DB も降格後へ更新される")
    XCTAssertTrue(
      resumed1.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 {
          return e.result == .fallback && e.policy == .auto && e.appliedMode == "auto"
        }
        return false
      })

    // 対照: 休眠子 s2 の再開は安全側降格しない（fail-closed で親へ .childFailed）。
    let s1Before = Support.outcomeCount(in: resumed1, sessionId: "s1")
    resumed1.submitHuman("resume:s2:info")
    Support.waitForOutcomes(in: resumed1, sessionId: "s1", atLeast: s1Before + 2)
    XCTAssertTrue(readLinesIfPresent(atPath: childPromptLog).isEmpty, "休眠子は安全側降格して起動しない")
    let resumedDelivered = Support.deliveredItems(in: resumed1, sessionId: "s1").flatMap { $0 }
    XCTAssertTrue(
      resumedDelivered.contains { $0.kind == .childFailed && $0.summary.contains("s2") })
    Support.shutdownAll(reg1)

    // 続けて .auto 保存済み会話を default のみ環境で再開 → .ask へ安全側降格。
    let defaultOnlyRoot = try makeApprovalStubCommand(
      named: "r32_def_root", config: ApprovalStubConfig(modes: ["default"], initialMode: "default"))
    let reg2 = HarnessHubRegistry(store: store)
    Support.assignRoles(reg2, ["w": Support.fake(.codex)])
    defer { Support.shutdownAll(reg2) }
    let resumed2 = try Support.awaitMain {
      try await reg2.openResumed(
        saved: try store.loadConversation(id: convId),
        options: Support.makeResumeOptions(
          launcher: { _ in defaultOnlyRoot }, contextProvider: provider, store: store))
    }
    XCTAssertEqual(resumed2.approvalPolicy, .ask, "auto 不可環境では安全側 ask へ降格して再開する")
    XCTAssertEqual(try store.loadConversation(id: convId).approvalPolicy, .ask)
    XCTAssertTrue(
      resumed2.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 {
          return e.result == .fallback && e.policy == .ask && e.appliedMode == "default"
        }
        return false
      })
  }

  private func verifyTwoStepNeverToAskAllFailClosedAndNewConversationNoDowngrade(
    convId: String,
    store: HarnessConversationStore,
    provider: StubHarnessContextProvider
  ) throws {
    let reg = HarnessHubRegistry(store: store)
    Support.assignRoles(reg, ["w": Support.fake(.codex)])
    defer { Support.shutdownAll(reg) }

    // 1. 全安全側不可（mode 候補空）時は fail-closed で再開失敗する。
    let noModeRoot = try makeApprovalStubCommand(
      named: "r32_nomode", config: ApprovalStubConfig(modes: [], initialMode: "other"))
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await reg.openResumed(
          saved: try store.loadConversation(id: convId),
          options: Support.makeResumeOptions(
            launcher: { _ in noModeRoot }, contextProvider: provider, store: store))
      }, "全安全側候補が不可なら fail-closed で再開失敗する")

    // 2. 対照: 新規会話（openNew）は安全側へ自動降格せず fail-closed。
    let defaultOnlyRoot = try makeApprovalStubCommand(
      named: "r32_new_def", config: ApprovalStubConfig(modes: ["default"], initialMode: "default"))
    for policy in [HarnessApprovalPolicy.never, .auto] {
      XCTAssertThrowsError(
        try Support.awaitMain {
          try await reg.openNew(
            Support.makeOptions(
              kind: .claude, approvalPolicy: policy, launcher: { _ in defaultOnlyRoot }))
        }, "新規会話の \(policy) は安全側へ降格せず fail-closed")
    }

    // 3. .never 保存済み会話を default のみ環境で再開すると never → auto(不可) → ask へ 2 段降格する。
    let resumed = try Support.awaitMain {
      try await reg.openResumed(
        saved: try store.loadConversation(id: convId),
        options: Support.makeResumeOptions(
          launcher: { _ in defaultOnlyRoot }, contextProvider: provider, store: store))
    }
    XCTAssertEqual(resumed.approvalPolicy, .ask)
    XCTAssertEqual(try store.loadConversation(id: convId).approvalPolicy, .ask)
    XCTAssertTrue(
      resumed.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 {
          return e.result == .fallback && e.policy == .ask && e.requestedMode == "bypassPermissions"
            && e.appliedMode == "default"
        }
        return false
      })
  }
}
