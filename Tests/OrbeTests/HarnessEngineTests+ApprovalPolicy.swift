import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testApprovalPolicyDeferredCreationResumeChildPropagationAndConnectFallback() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "codex-worker", source: .user), instructions: "work"))

    let firstRegistry = HarnessHubRegistry()

    Support.assignRoles(firstRegistry, ["codex-worker": Support.fake(.codex)])
    let convId = UUID().uuidString
    let hub = try Support.awaitMain {
      try await firstRegistry.openNew(
        Support.makeOptions(
          conversationId: convId, kind: .claude, approvalPolicy: .auto,
          contextProvider: provider, store: store))
    }

    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(switched, .switched(.never))
    XCTAssertEqual(try store.listConversations(), [], "未実体化の空会話はポリシー変更だけでは DB 作成しない")

    hub.submitHuman(
      "!session-info\n"
        + (try Support.toolLine("Agent", ["role": "codex-worker", "prompt": "!session-info"])))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(try queryFakeACPMode(in: hub, sessionId: "s1"), "bypassPermissions")
    XCTAssertEqual(try queryFakeACPMode(in: hub, sessionId: "s2"), "agent-full-access")
    Support.shutdownAll(firstRegistry)

    let resumedRegistry = HarnessHubRegistry()
    Support.assignRoles(resumedRegistry, ["codex-worker": Support.fake(.codex)])
    defer { Support.shutdownAll(resumedRegistry) }
    let saved = try store.loadConversation(id: convId)
    XCTAssertEqual(saved.approvalPolicy, .never)
    let resumed = try Support.awaitMain {
      try await resumedRegistry.openResumed(
        saved: saved, options: Support.makeResumeOptions(contextProvider: provider, store: store))
    }
    XCTAssertEqual(resumed.approvalPolicy, .never)
    resumed.submitHuman(
      "!session-info\n"
        + (try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"])))
    Support.waitForOutcomes(in: resumed, sessionId: "s1", atLeast: 4)
    XCTAssertEqual(try queryFakeACPMode(in: resumed, sessionId: "s1"), "bypassPermissions")
    XCTAssertEqual(try queryFakeACPMode(in: resumed, sessionId: "s2"), "agent-full-access")

    try verifyAgyNeverFallbackVsAutoFailClosed(registry: resumedRegistry)
  }

  func testNeverPolicyAutoApprovesResidualPermissionsWithOptionPriorityAndGuards() throws {
    let permLog = TestScratch.caseDir.appendingPathComponent("residual-perm.log").path
    let cmd = try makeApprovalStubCommand(
      named: "residual", config: ApprovalStubConfig(permLogPath: permLog))

    let askHub = try openHub(Support.makeOptions(approvalPolicy: .ask, launcher: { _ in cmd }))
    defer { Support.shutdown(askHub) }
    askHub.submitHuman("perm:ask-check:allow_once,reject_once")
    let askInquiry = try Support.waitForPermission(in: askHub, title: "ask-check")
    try askHub.answer(inquiryId: askInquiry.id, with: .permission(optionId: "opt_0_allow_once"))
    Support.waitForOutcomes(in: askHub, atLeast: 1)

    let neverHub = try openHub(Support.makeOptions(approvalPolicy: .never, launcher: { _ in cmd }))
    defer { Support.shutdown(neverHub) }
    neverHub.submitHuman(
      "perm:p-both:reject_once,allow_always,allow_once\n"
        + "perm:p-always:reject_once,allow_always\n"
        + "perm:p-reject-only:reject_once")

    let manual = try Support.waitForPermission(in: neverHub, title: "p-reject-only")
    XCTAssertEqual(manual.sessionId, "s1")
    let lines = readLinesIfPresent(atPath: permLog)
    XCTAssertTrue(lines.contains("p-both:opt_2_allow_once"), "allowOnce を allowAlways より優先する")
    XCTAssertTrue(lines.contains("p-always:opt_1_allow_always"), "allowOnce 不在時は allowAlways を選ぶ")
    let autoApprovedTitles = neverHub.entries(forSession: "s1").compactMap { entry -> String? in
      if case .autoApproved(let title) = entry { return title }
      return nil
    }
    XCTAssertEqual(autoApprovedTitles, ["p-both", "p-always"])

    _ = neverHub.interrupt()
    Support.waitForOutcomes(in: neverHub, atLeast: 1)
    XCTAssertTrue(
      readLinesIfPresent(atPath: permLog).contains("p-reject-only:cancelled"),
      "中断後は自動許可ではなく cancelled で閉じる")
  }

  func testDynamicSwitchPreflightExclusionsQueueingAndUnexpectedRootExit() throws {
    try verifyPreflightRejectsWithoutRPCAndModelPolicyMutualExclusion()
    try verifyUnexpectedRootExitDuringSwitchEntersFatalPath()
  }

  func testElevateToNeverDrainsResolvablePermissionsKeepingQuestionsAndNonResolvable() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let permLog = TestScratch.caseDir.appendingPathComponent("drain-perm.log").path
    let rootCmd = try makeApprovalStubCommand(
      named: "drain_root", config: ApprovalStubConfig(permLogPath: permLog))
    let childCmd = try makeApprovalStubCommand(
      named: "drain_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", permLogPath: permLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "worker", source: .user), instructions: "w"))

    let convId = UUID().uuidString
    let hub = try openHub(
      Support.makeOptions(
        conversationId: convId, approvalPolicy: .ask,
        launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider, store: store))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["worker": Support.fake(.codex)])

    hub.submitHuman(
      "ask:確認質問\n"
        + "spawn:worker:perm:child-perm:allow_always|perm:child-none:reject_once\n"
        + "perm:root-perm:allow_once,reject_once")
    pumpMain(
      until: { hub.inquiries.count == 3 },
      timeout: Support.timeout, "質問 1 件 + 親許可 + 子許可の 3 件が並ぶ")

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(res, .switched(.never))

    pumpMain(
      until: {
        let lines = self.readLinesIfPresent(atPath: permLog)
        return lines.contains("root-perm:opt_0_allow_once")
          && lines.contains("child-perm:opt_0_allow_always")
          && hub.inquiries.contains {
            if case .permission(let info) = $0.kind { return info.title == "child-none" }
            return false
          }
      },
      timeout: Support.timeout, "許可可能 2 件が一括解消し、質問型と許可系皆無が残る")

    XCTAssertTrue(hub.inquiries.contains { !$0.isPermission }, "質問型は一括解消せず保持する")
    XCTAssertEqual(try store.loadConversation(id: convId).approvalPolicy, .never)
  }

  private func verifyAgyNeverFallbackVsAutoFailClosed(registry: HarnessHubRegistry) throws {
    let defaultOnlyCmd = try makeApprovalStubCommand(
      named: "agy_default_only",
      config: ApprovalStubConfig(modes: ["default"], initialMode: "default"))

    let agyNever = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(kind: .agy, approvalPolicy: .never, launcher: { _ in defaultOnlyCmd }))
    }
    defer { Support.shutdown(agyNever) }
    let entries = agyNever.entries(forSession: "s1")
    XCTAssertGreaterThanOrEqual(entries.count, 2)
    guard case .connected = entries[0], case .approvalPolicy(let fb) = entries[1] else {
      return XCTFail("agy .never の default フォールバックは .connected 直後に記録される: \(entries)")
    }
    XCTAssertEqual(fb.result, .fallback)
    XCTAssertEqual(fb.requestedMode, "auto")
    XCTAssertEqual(fb.appliedMode, "default")

    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openNew(
          Support.makeOptions(kind: .agy, approvalPolicy: .auto, launcher: { _ in defaultOnlyCmd }))
      },
      "agy .auto は default しか無ければ暗黙格下げせず接続失敗する")
  }

  private func verifyPreflightRejectsWithoutRPCAndModelPolicyMutualExclusion() throws {
    let modeEntered = TestScratch.caseDir.appendingPathComponent("excl-mode.in").path
    let modeRelease = TestScratch.caseDir.appendingPathComponent("excl-mode.go").path
    let modelEntered = TestScratch.caseDir.appendingPathComponent("excl-model.in").path
    let modelRelease = TestScratch.caseDir.appendingPathComponent("excl-model.go").path
    let promptLog = TestScratch.caseDir.appendingPathComponent("excl-prompt.log").path

    let rootCmd = try makeApprovalStubCommand(
      named: "excl_root",
      config: ApprovalStubConfig(
        gateMode: "bypassPermissions", gateEnteredPath: modeEntered, gateReleasePath: modeRelease,
        gateModelEnteredPath: modelEntered, gateModelReleasePath: modelRelease,
        promptLogPath: promptLog))
    let unsupportedChildCmd = try makeApprovalStubCommand(
      named: "excl_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent"], initialMode: "workspace-write"))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "limited", source: .user), instructions: "l"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : unsupportedChildCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: modeRelease)
      try? touchFlag(atPath: modelRelease)
      Support.shutdown(hub)
    }
    Support.assignRoles(hub, ["limited": Support.fake(.codex)])

    try verifyPreflightRejection(hub: hub, modeEntered: modeEntered, modeRelease: modeRelease)

    try verifyMutualExclusionAndQueueing(
      hub: hub,
      paths: MutualExclusionPaths(
        modeEntered: modeEntered, modeRelease: modeRelease,
        modelEntered: modelEntered, modelRelease: modelRelease, promptLog: promptLog))
  }

  private struct MutualExclusionPaths {
    let modeEntered: String
    let modeRelease: String
    let modelEntered: String
    let modelRelease: String
    let promptLog: String
  }

  private func verifyPreflightRejection(
    hub: HarnessHub, modeEntered: String, modeRelease: String
  ) throws {
    let limitedRootLog = TestScratch.caseDir.appendingPathComponent("excl-limited-root.log").path
    let limitedRootCmd = try makeApprovalStubCommand(
      named: "excl_limited_root",
      config: ApprovalStubConfig(
        modes: ["default"], initialMode: "default", modeLogPath: limitedRootLog))
    let limitedRootHub = try openHub(
      Support.makeOptions(approvalPolicy: .ask, launcher: { _ in limitedRootCmd }))
    defer { Support.shutdown(limitedRootHub) }
    let logBefore = readLinesIfPresent(atPath: limitedRootLog).count
    let preflight = try Support.awaitMain { await limitedRootHub.setApprovalPolicy(.never) }
    guard case .rejected = preflight else { return XCTFail("親非対応なら事前拒否: \(preflight)") }
    XCTAssertEqual(readLinesIfPresent(atPath: limitedRootLog).count, logBefore, "事前拒否では RPC を送らない")
    XCTAssertEqual(limitedRootHub.approvalPolicy, .ask)
    XCTAssertTrue(
      limitedRootHub.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      })

    hub.submitHuman("spawn:limited:ask:子質問")
    pumpMain(until: { hub.inquiries.count == 1 }, timeout: Support.timeout)
    try touchFlag(atPath: modeRelease)
    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(switched, .switched(.never))
    XCTAssertEqual(hub.approvalPolicy, .never)
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected, "非対応子は隔離・解放される")
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      })
    try? FileManager.default.removeItem(atPath: modeEntered)
    try? FileManager.default.removeItem(atPath: modeRelease)
    let restored = try Support.awaitMain { await hub.setApprovalPolicy(.ask) }
    XCTAssertEqual(restored, .switched(.ask))
    let qId = try XCTUnwrap(hub.inquiries.first?.id)
    try hub.answer(inquiryId: qId, with: .question(answers: ["OK"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
  }

  private func verifyMutualExclusionAndQueueing(
    hub: HarnessHub,
    paths: MutualExclusionPaths
  ) throws {
    var switchResult: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchResult = await hub.setApprovalPolicy(.never) }
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: paths.modeEntered) && hub.isApprovalPolicySwitching
      },
      timeout: Support.timeout)
    XCTAssertEqual(hub.modelSwitchBlocker, .approvalPolicySwitching)
    guard
      case .rejected = try Support.awaitMain({ await hub.setModel("fake-large", origin: .manual) })
    else {
      return XCTFail("承認ポリシー切替中は setModel を拒否する")
    }
    guard case .rejected = try Support.awaitMain({ await hub.setApprovalPolicy(.ask) }) else {
      return XCTFail("承認ポリシー切替中は重複切替を拒否する")
    }
    hub.submitHuman("queued-during-switch")
    XCTAssertEqual(hub.queuedHumanInputs, ["queued-during-switch"])
    let outcomesBefore = Support.outcomeCount(in: hub)
    let promptsBefore = readLinesIfPresent(atPath: paths.promptLog).count
    try touchFlag(atPath: paths.modeRelease)
    pumpMain(until: { switchResult == .switched(.never) }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, atLeast: outcomesBefore + 1)
    XCTAssertGreaterThan(
      readLinesIfPresent(atPath: paths.promptLog).count, promptsBefore,
      "切替完了後に保留入力が自動開始される")
    XCTAssertEqual(readLinesIfPresent(atPath: paths.promptLog).last, "bypassPermissions")

    var modelResult: HarnessSetModelResult?
    Task { @MainActor in modelResult = await hub.setModel("fake-large", origin: .manual) }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: paths.modelEntered) && hub.isModelSwitching },
      timeout: Support.timeout)
    XCTAssertEqual(hub.approvalPolicySwitchBlocker, .modelSwitching)
    guard case .rejected = try Support.awaitMain({ await hub.setApprovalPolicy(.ask) }) else {
      return XCTFail("モデル切替中は承認ポリシー切替を拒否する")
    }
    try touchFlag(atPath: paths.modelRelease)
    pumpMain(until: { modelResult == .switched("fake-large") }, timeout: Support.timeout)
  }

  private func verifyUnexpectedRootExitDuringSwitchEntersFatalPath() throws {
    let crashCmd = try makeApprovalStubCommand(
      named: "crash_switch",
      config: ApprovalStubConfig(crashOnGateMode: "bypassPermissions"))
    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { _ in crashCmd }, onFatal: { fatalReason = $0 }))
    defer { Support.shutdown(hub) }

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("親終了時は rejected で返る") }
    pumpMain(until: { fatalReason != nil }, timeout: Support.timeout, "親の予期せぬ終了は onFatal へ合流する")
    XCTAssertFalse(
      hub.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      },
      "親の予期せぬ終了時は拒否履歴を汚さない")
  }
}
