import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testParentInvalidAndMissingModeResponsesTriggerRollbackAndFatalWhenUnrecoverable() throws {
    try verifyInvalidResponseTriggersRollbackAndFatalWhenRootUnrecoverable()
    try verifyEmptyOptionsMissingModeStillRollsBackRootAndChild()
  }

  func testRootExitingWhileWaitingForChildRPCDoesNotCommitSwitchAndTriggersFatal() throws {
    let dir = TestScratch.caseDir
    let rootPidPath = dir.appendingPathComponent("r2-exit-root.pid").path
    let childIn = dir.appendingPathComponent("r2-exit-child.in").path
    let childGo = dir.appendingPathComponent("r2-exit-child.go").path
    let childPermLog = dir.appendingPathComponent("r2-exit-child-perm.log").path

    let store = HarnessConversationStore.open()
    defer { store.close() }
    let rootCmd = try makeApprovalStubCommand(
      named: "r2_exit_root", config: ApprovalStubConfig(pidPath: rootPidPath))
    let childCmd = try makeApprovalStubCommand(
      named: "r2_exit_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        gateMode: "agent-full-access", gateEnteredPath: childIn, gateReleasePath: childGo,
        permLogPath: childPermLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "w", source: .user), instructions: "w"))

    let convId = UUID().uuidString
    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        conversationId: convId, approvalPolicy: .ask,
        launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider, store: store, onFatal: { fatalReason = $0 }))
    defer {
      try? touchFlag(atPath: childGo)
      Support.shutdown(hub)
    }

    let rootPid = try HarnessTestSupport.waitForPid(atPath: rootPidPath)
    let rootConn = try XCTUnwrap(hub.rootSession.connection)
    Support.assignRoles(hub, ["w": Support.fake(.codex)])
    hub.submitHuman("spawn:w:perm:child-perm:allow_once")
    pumpMain(until: { hub.inquiries.count == 1 }, timeout: Support.timeout)
    XCTAssertEqual(try store.loadConversation(id: convId).approvalPolicy, .ask)

    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }
    pumpMain(until: { FileManager.default.fileExists(atPath: childIn) }, timeout: Support.timeout)

    _ = kill(rootPid, SIGKILL)
    let deadline = Date().addingTimeInterval(3.0)
    while !rootConn.hasExited, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.002)
    }
    XCTAssertTrue(rootConn.hasExited)
    let direct = hub.rejectIfRootExitedDuringSwitch(rootConn)
    guard case .rejected = direct else {
      return XCTFail(
        "親終了済みなら rejectIfRootExitedDuringSwitch が rejected を返す: \(String(describing: direct))")
    }
    XCTAssertNotNil(fatalReason, "親の予期せぬ終了は致命終了へ合流する")

    try touchFlag(atPath: childGo)
    pumpMain(until: { switchRes != nil }, timeout: Support.timeout)
    guard case .rejected = switchRes else {
      return XCTFail("親終了後の切替は rejected: \(String(describing: switchRes))")
    }
    XCTAssertEqual(hub.approvalPolicy, .ask, "親終了後は .never へ確定しない")
    XCTAssertEqual(
      try store.loadConversation(id: convId).approvalPolicy, .ask, "DB も .never へ更新しない")
    XCTAssertFalse(hasAutoApprovedEntry(in: hub, sessionId: "s2"), "子の保留許可を自動承認しない")
  }

  func testRealACPModeBasedNextTurnAndUnappliedDowngradeMatrix() throws {
    try verifyAgyRealACPModeNextTurnAndNoFalseDowngrade()
    try verifyAccidentalElevationRecoveryHasNoNextTurnWarning()
    try verifyCodexRealACPModeDowngradeAndStrictVsUpgradeCases()
  }

  private func verifyInvalidResponseTriggersRollbackAndFatalWhenRootUnrecoverable() throws {
    let rootLog = TestScratch.caseDir.appendingPathComponent("r2-inv-root.log").path
    let rootCmd = try makeApprovalStubCommand(
      named: "r2_inv_root",
      config: ApprovalStubConfig(
        invalidResponseModes: ["bypassPermissions"], modeLogPath: rootLog))
    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { _ in rootCmd }, onFatal: { fatalReason = $0 }))
    defer { Support.shutdown(hub) }

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("invalidResponse は rejected: \(res)") }
    XCTAssertNil(fatalReason, "ロールバック RPC が成功すれば致命終了しない")
    XCTAssertEqual(
      readLinesIfPresent(atPath: rootLog), ["bypassPermissions", "default"],
      "invalidResponse 後はキャッシュ省略せず旧 default へのロールバック RPC を実送信する")

    let fatalCmd = try makeApprovalStubCommand(
      named: "r2_inv_fatal",
      config: ApprovalStubConfig(
        rejectModes: ["default"], invalidResponseModes: ["bypassPermissions"]))
    var fatalMsg: String?
    let fatalHub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { _ in fatalCmd }, onFatal: { fatalMsg = $0 }))
    defer { Support.shutdown(fatalHub) }

    let fatalRes = try Support.awaitMain { await fatalHub.setApprovalPolicy(.never) }
    guard case .rejected = fatalRes else { return XCTFail("復帰不能時は rejected: \(fatalRes)") }
    pumpMain(until: { fatalMsg != nil }, timeout: Support.timeout, "invalidResponse 後の復帰不能は致命終了")
    XCTAssertTrue(fatalHub.isClosing)
  }

  private func verifyEmptyOptionsMissingModeStillRollsBackRootAndChild() throws {
    let dir = TestScratch.caseDir
    let rootLog = dir.appendingPathComponent("r2-empty-root.log").path
    let childLog = dir.appendingPathComponent("r2-empty-child.log").path
    let rootCmd = try makeApprovalStubCommand(
      named: "r2_empty_root",
      config: ApprovalStubConfig(emptyOptionsModes: ["bypassPermissions"], modeLogPath: rootLog))
    let childCmd = try makeApprovalStubCommand(
      named: "r2_empty_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        emptyOptionsModes: ["agent-full-access"], modeLogPath: childLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "w", source: .user), instructions: "w"))

    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider, onFatal: { fatalReason = $0 }))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["w": Support.fake(.codex)])

    hub.submitHuman("spawn:w:ask:q")
    pumpMain(until: { hub.inquiries.count == 1 }, timeout: Support.timeout)

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("mode 欠落時は rejected: \(res)") }
    XCTAssertNil(fatalReason, "lastKnownModeOption により親が旧 default へ復帰でき致命終了しない")
    XCTAssertEqual(readLinesIfPresent(atPath: rootLog), ["bypassPermissions", "default"])
    XCTAssertEqual(readLinesIfPresent(atPath: childLog), ["agent-full-access", "workspace-write"])
    XCTAssertTrue(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected, "子も復帰成功し継続する")
  }

  private func verifyAgyRealACPModeNextTurnAndNoFalseDowngrade() throws {
    let dir = TestScratch.caseDir
    let ready1 = dir.appendingPathComponent("m16-agy1-ready.flag").path
    let done1 = dir.appendingPathComponent("m16-agy1-done.flag").path
    let agyFull = try makeApprovalStubCommand(
      named: "m16_agy_full",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default"))
    let hub1 = try openHub(
      Support.makeOptions(kind: .agy, approvalPolicy: .never, launcher: { _ in agyFull }))
    defer {
      try? touchFlag(atPath: done1)
      Support.shutdown(hub1)
    }

    hub1.submitHuman("signal-flag:\(ready1)\nwait-flag:\(done1)")
    pumpMain(until: { FileManager.default.fileExists(atPath: ready1) }, timeout: Support.timeout)

    XCTAssertEqual(try Support.awaitMain { await hub1.setApprovalPolicy(.auto) }, .switched(.auto))
    XCTAssertFalse(hub1.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(latestSwitchedEntry(in: hub1)?.appliesOnNextTurn, false)

    XCTAssertEqual(
      try Support.awaitMain { await hub1.setApprovalPolicy(.never) }, .switched(.never))
    XCTAssertEqual(try Support.awaitMain { await hub1.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertFalse(hub1.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(latestSwitchedEntry(in: hub1)?.appliesOnNextTurn, true)
    try touchFlag(atPath: done1)
    Support.waitForOutcomes(in: hub1, atLeast: 1)

    let ready2 = dir.appendingPathComponent("m16-agy2-ready.flag").path
    let done2 = dir.appendingPathComponent("m16-agy2-done.flag").path
    let agyDef = try makeApprovalStubCommand(
      named: "m16_agy_def", config: ApprovalStubConfig(modes: ["default"], initialMode: "default"))
    let hub2 = try openHub(
      Support.makeOptions(kind: .agy, approvalPolicy: .never, launcher: { _ in agyDef }))
    defer {
      try? touchFlag(atPath: done2)
      Support.shutdown(hub2)
    }
    hub2.submitHuman("signal-flag:\(ready2)\nwait-flag:\(done2)")
    pumpMain(until: { FileManager.default.fileExists(atPath: ready2) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub2.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertFalse(hub2.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(latestSwitchedEntry(in: hub2)?.appliesOnNextTurn, false)
  }

  private func verifyAccidentalElevationRecoveryHasNoNextTurnWarning() throws {
    let dir = TestScratch.caseDir
    for (kind, modes, initial) in [
      (
        HarnessAgentKind.codex, ["workspace-write", "agent", "agent-full-access"], "workspace-write"
      ),
      (HarnessAgentKind.agy, ["default", "auto", "accept-edits"], "default"),
    ] {
      let ready = dir.appendingPathComponent("m16-rec-\(kind.rawValue)-r.flag").path
      let done = dir.appendingPathComponent("m16-rec-\(kind.rawValue)-d.flag").path
      let cmd = try makeApprovalStubCommand(
        named: "m16_rec_\(kind.rawValue)",
        config: ApprovalStubConfig(modes: modes, initialMode: initial))
      let hub = try openHub(
        Support.makeOptions(kind: kind, approvalPolicy: .ask, launcher: { _ in cmd }))
      defer {
        try? touchFlag(atPath: done)
        Support.shutdown(hub)
      }
      hub.submitHuman("signal-flag:\(ready)\nwait-flag:\(done)")
      pumpMain(until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout)

      XCTAssertEqual(
        try Support.awaitMain { await hub.setApprovalPolicy(.never) }, .switched(.never))
      XCTAssertEqual(latestSwitchedEntry(in: hub)?.appliesOnNextTurn, false)
      XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.ask) }, .switched(.ask))
      XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)
      XCTAssertEqual(latestSwitchedEntry(in: hub)?.appliesOnNextTurn, false)
    }
  }

  private func verifyCodexRealACPModeDowngradeAndStrictVsUpgradeCases() throws {
    let dir = TestScratch.caseDir
    let ready = dir.appendingPathComponent("m16-codex-r.flag").path
    let done = dir.appendingPathComponent("m16-codex-d.flag").path
    let cmd = try makeApprovalStubCommand(
      named: "m16_codex",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"], initialMode: "workspace-write"))
    let hub = try openHub(
      Support.makeOptions(kind: .codex, approvalPolicy: .never, launcher: { _ in cmd }))
    defer {
      try? touchFlag(atPath: done)
      Support.shutdown(hub)
    }

    hub.submitHuman("signal-flag:\(ready)\nwait-flag:\(done)")
    pumpMain(until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.auto) }, .switched(.auto))
    XCTAssertTrue(hub.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(latestSwitchedEntry(in: hub)?.appliesOnNextTurn, true)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertTrue(hub.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(latestSwitchedEntry(in: hub)?.appliesOnNextTurn, true)
    try touchFlag(atPath: done)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)

    try? FileManager.default.removeItem(atPath: ready)
    try? FileManager.default.removeItem(atPath: done)
    hub.submitHuman("signal-flag:\(ready)\nwait-flag:\(done)")
    pumpMain(until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.auto) }, .switched(.auto))
    XCTAssertEqual(latestSwitchedEntry(in: hub)?.appliesOnNextTurn, true)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.never) }, .switched(.never))
    XCTAssertEqual(latestSwitchedEntry(in: hub)?.appliesOnNextTurn, false)
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)
    try touchFlag(atPath: done)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    try? FileManager.default.removeItem(atPath: ready)
    hub.submitHuman("signal-flag:\(ready)\nwait-cancel")
    pumpMain(until: { FileManager.default.fileExists(atPath: ready) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.ask) }, .switched(.ask))
    XCTAssertTrue(hub.hasUnappliedStrictApprovalDowngrade)
    _ = hub.interrupt()
    XCTAssertFalse(hub.hasUnappliedStrictApprovalDowngrade)
    Support.waitForOutcomes(in: hub, atLeast: 3)
  }

  private func latestSwitchedEntry(in hub: HarnessHub) -> HarnessApprovalPolicyEntry? {
    hub.entries(forSession: "s1").compactMap { entry -> HarnessApprovalPolicyEntry? in
      if case .approvalPolicy(let e) = entry, e.result == .switched { return e }
      return nil
    }.last
  }
}
