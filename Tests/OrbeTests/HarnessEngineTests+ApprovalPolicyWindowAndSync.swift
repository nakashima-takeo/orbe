import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 承認ポリシーの厳格化切替待機窓（#1）・ターン前収束中の中断境界（#2）・
/// 終了済みプロセスに対する保留許可自動承認抑止（#7）を守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `.never` からの厳格化切替待機窓中に届いた `session/request_permission` は自動承認も手動確認への投入もされず
  /// 切替の完了を待ち、厳格化成功時は判定し直して手動確認へ回り、
  /// 親失敗・事前検証拒否で `.never` 維持終了した場合のみ自動許可される。
  func testStricteningFromNeverHoldsPermissionsUntilOutcomeAndAutoResolvesOnlyOnRevert() throws {
    try verifyStricteningSuccessHandsOffHeldPermissionToManual()
    try verifyStricteningParentFailureAutoResolvesHeldPermission()
    try verifyStricteningPreflightFailureAfterPreTurnSyncAutoResolvesHeldPermission()
  }

  /// `syncApprovalPolicyBeforeTurnIfNeeded` の RPC 待機中に `hub.interrupt()` が走った場合、
  /// RPC 成功復帰で幽霊ターンも偽 `childDone` も起きず、非切断失敗復帰でも偽 `childFailed` を送らず
  /// 旧モード接続のみ解放される。
  func testPreTurnSyncInterruptedDuringRPCAvoidsGhostTurnAndFalseChildFailed() throws {
    try verifyPreTurnSyncInterruptedBeforeSuccessSkipsGhostTurn()
    try verifyPreTurnSyncInterruptedBeforeFailureSkipsFalseChildFailed()
  }

  /// `drainPermissionsInBatch` はプロセス終了済み（`conn.hasExited == true`）のセッションへ
  /// 偽の `.autoApproved` を記録せず `.cancelled` を返し、対照として生存中セッションのみ自動許可する。
  func testDrainPermissionsInBatchCancelsExitedProcessWithoutFakeAutoApproved() throws {
    let dir = TestScratch.caseDir
    let childPidPath = dir.appendingPathComponent("drain-exited-child.pid").path
    let rootCmd = try makeApprovalStubCommand(
      named: "drain_alive_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "drain_dead_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", pidPath: childPidPath))

    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "w", source: .user), instructions: "w"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["w": Support.fake(.codex)])

    hub.submitHuman("spawn:w:perm:dead-perm:allow_once\nperm:alive-perm:allow_once")
    pumpMain(until: { hub.inquiries.count == 2 }, timeout: Support.timeout)
    let childSession = try XCTUnwrap(hub.sessionById["s2"])
    let childConn = try XCTUnwrap(childSession.connection)
    let childPid = try HarnessTestSupport.waitForPid(atPath: childPidPath)

    // ioQueue 上で hasExited == true になるまでメインスレッドを占有し、
    // onExit / withdrawPermission 到達前の競合窓（acceptsTools == true かつ hasExited == true）を再現する。
    _ = kill(childPid, SIGKILL)
    let deadline = Date().addingTimeInterval(3.0)
    while !childConn.hasExited, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.002)
    }
    XCTAssertTrue(childConn.hasExited, "前提: ioQueue で子プロセス終了が検知済み")
    XCTAssertTrue(childSession.acceptsTools, "前提: メインスレッド未処理のため acceptsTools == true")
    XCTAssertEqual(hub.inquiries.count, 2)

    let drained = hub.drainPermissionsInBatch()
    hub.resumeDrainedPermissions(drained)
    let bySession = Dictionary(uniqueKeysWithValues: drained.map { ($0.0.sessionId, $0.1) })
    XCTAssertEqual(bySession["s2"], .cancelled, "終了済みプロセスの保留許可は .cancelled にする")
    XCTAssertEqual(
      bySession["s1"], .selected(optionId: "opt_0_allow_once"), "対照: 生存中セッションは自動許可する")
    XCTAssertFalse(
      hub.entries(forSession: "s2").contains {
        if case .autoApproved = $0 { return true }
        return false
      }, "終了済みプロセスへ偽の .autoApproved を記録してはならない")
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .autoApproved(let title) = $0 { return title == "alive-perm" }
        return false
      })
  }

  // MARK: - #1 Helpers

  private func verifyStricteningSuccessHandsOffHeldPermissionToManual() throws {
    let dir = TestScratch.caseDir
    let entered = dir.appendingPathComponent("st-ok.in").path
    let release = dir.appendingPathComponent("st-ok.go").path
    let permLog = dir.appendingPathComponent("st-ok-perm.log").path
    let cmd = try makeApprovalStubCommand(
      named: "st_ok_root",
      config: ApprovalStubConfig(
        gateMode: "default", gateEnteredPath: entered, gateReleasePath: release,
        permLogPath: permLog))

    let hub = try openHub(Support.makeOptions(approvalPolicy: .never, launcher: { _ in cmd }))
    defer {
      try? touchFlag(atPath: release)
      Support.shutdown(hub)
    }

    hub.submitHuman("wait-flag:\(entered)\nperm:strict-win:allow_once,reject_once")
    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.ask) }

    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: entered)
          && hub.stricteningPermissionWaiters.count == 1
      },
      timeout: Support.timeout, "厳格化待機窓中に届いた許可要求は切替の完了を待つ")
    XCTAssertTrue(
      holds(for: 0.15) {
        self.readLinesIfPresent(atPath: permLog).isEmpty && hub.inquiries.isEmpty
      }, "厳格化待機窓中は自動応答も手動確認への投入もしない")
    XCTAssertFalse(hasAutoApprovedEntry(in: hub, sessionId: "s1"))

    try touchFlag(atPath: release)
    pumpMain(until: { switchRes == .switched(.ask) }, timeout: Support.timeout)
    pumpMain(
      until: { hub.inquiries.count == 1 }, timeout: Support.timeout,
      "厳格化成功後は判定し直して手動確認へ回す")
    XCTAssertTrue(readLinesIfPresent(atPath: permLog).isEmpty)
    XCTAssertFalse(hasAutoApprovedEntry(in: hub, sessionId: "s1"))

    let inquiry = try XCTUnwrap(hub.inquiries.first)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "opt_0_allow_once"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(readLinesIfPresent(atPath: permLog), ["strict-win:opt_0_allow_once"])
  }

  private func verifyStricteningParentFailureAutoResolvesHeldPermission() throws {
    let dir = TestScratch.caseDir
    let entered = dir.appendingPathComponent("st-fail.in").path
    let release = dir.appendingPathComponent("st-fail.go").path
    let permLog = dir.appendingPathComponent("st-fail-perm.log").path
    let cmd = try makeApprovalStubCommand(
      named: "st_fail_root",
      config: ApprovalStubConfig(
        rejectModes: ["default"], gateMode: "default",
        gateEnteredPath: entered, gateReleasePath: release, permLogPath: permLog))

    let hub = try openHub(Support.makeOptions(approvalPolicy: .never, launcher: { _ in cmd }))
    defer {
      try? touchFlag(atPath: release)
      Support.shutdown(hub)
    }

    hub.submitHuman("wait-flag:\(entered)\nperm:revert-win:allow_once,reject_once")
    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.ask) }

    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: entered)
          && hub.stricteningPermissionWaiters.count == 1
      },
      timeout: Support.timeout)
    XCTAssertTrue(
      holds(for: 0.15) {
        self.readLinesIfPresent(atPath: permLog).isEmpty && hub.inquiries.isEmpty
      }, "親 RPC 完了前は自動承認せず切替の完了を待つ")

    try touchFlag(atPath: release)
    pumpMain(
      until: {
        if case .rejected = switchRes { return true }
        return false
      },
      timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(hub.approvalPolicy, .never)
    XCTAssertEqual(readLinesIfPresent(atPath: permLog), ["revert-win:opt_0_allow_once"])
    XCTAssertTrue(hasAutoApprovedEntry(in: hub, sessionId: "s1"))
  }

  private func verifyStricteningPreflightFailureAfterPreTurnSyncAutoResolvesHeldPermission() throws
  {
    let dir = TestScratch.caseDir
    let connIn = dir.appendingPathComponent("st-pre-conn.in").path
    let connGo = dir.appendingPathComponent("st-pre-conn.go").path
    let syncIn = dir.appendingPathComponent("st-pre-sync.in").path
    let syncGo = dir.appendingPathComponent("st-pre-sync.go").path
    let askStarted = dir.appendingPathComponent("st-pre-ask.flag").path
    let permLog = dir.appendingPathComponent("st-pre-perm.log").path

    // 親は default（.ask）非対応で、子のターン前収束待機後に事前候補検査で .never 維持拒否となる。
    let rootCmd = try makeApprovalStubCommand(
      named: "st_pre_root",
      config: ApprovalStubConfig(
        modes: ["auto", "bypassPermissions"], initialMode: "auto", permLogPath: permLog))
    let childCmd = try makeApprovalStubCommand(
      named: "st_pre_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "agent",
        gateMode: "agent-full-access", gateEnteredPath: syncIn, gateReleasePath: syncGo,
        gateConnectEnteredPath: connIn, gateConnectReleasePath: connGo))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "syncer", source: .user), instructions: "s"
      ))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .auto, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: connGo)
      try? touchFlag(atPath: syncGo)
      try? touchFlag(atPath: askStarted)
      Support.shutdown(hub)
    }

    Support.assignRoles(hub, ["syncer": Support.fake(.codex)])

    hub.submitHuman("spawn:syncer:info\nwait-flag:\(askStarted)\nperm:preflight-win:allow_once")
    pumpMain(until: { FileManager.default.fileExists(atPath: connIn) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.never) }, .switched(.never))
    try touchFlag(atPath: connGo)
    pumpMain(until: { FileManager.default.fileExists(atPath: syncIn) }, timeout: Support.timeout)

    // 子のターン前収束中に .ask 厳格化を開始 → 待機窓で親許可が切替の完了を待ち、収束後の事前拒否で自動許可。
    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.ask) }
    pumpMain(until: { hub.isApprovalPolicySwitching }, timeout: Support.timeout)
    try touchFlag(atPath: askStarted)
    pumpMain(until: { hub.stricteningPermissionWaiters.count == 1 }, timeout: Support.timeout)
    XCTAssertTrue(
      holds(for: 0.15) {
        self.readLinesIfPresent(atPath: permLog).isEmpty && hub.inquiries.isEmpty
      })

    try touchFlag(atPath: syncGo)
    pumpMain(
      until: {
        if case .rejected = switchRes { return true }
        return false
      },
      timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 1)
    XCTAssertEqual(hub.approvalPolicy, .never)
    XCTAssertEqual(readLinesIfPresent(atPath: permLog), ["preflight-win:opt_0_allow_once"])
    XCTAssertTrue(hasAutoApprovedEntry(in: hub, sessionId: "s1"))
  }

  // MARK: - #2 Helpers

  private func verifyPreTurnSyncInterruptedBeforeSuccessSkipsGhostTurn() throws {
    let (hub, paths) = try setupPreTurnSyncInterruptFixture(
      prefix: "sync_int_ok", rejectAgent: false)
    defer {
      try? touchFlag(atPath: paths.connGo)
      try? touchFlag(atPath: paths.syncGo)
      Support.shutdown(hub)
    }

    _ = hub.interrupt()
    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    try touchFlag(atPath: paths.syncGo)

    pumpMain(
      until: { hub.sessionById["s2"]?.isPreTurnApprovalSyncing == false },
      timeout: Support.timeout)
    XCTAssertTrue(
      holds(for: 0.15) {
        self.readLinesIfPresent(atPath: paths.promptLog).isEmpty
          && Support.outcomeCount(in: hub, sessionId: "s1") == s1Outcomes
          && Support.outcomeCount(in: hub, sessionId: "s2") == 0
      }, "収束 RPC 待機中に中断された後、RPC 成功復帰しても幽霊ターン起動や親再起動が起きない")
  }

  private func verifyPreTurnSyncInterruptedBeforeFailureSkipsFalseChildFailed() throws {
    let (hub, paths) = try setupPreTurnSyncInterruptFixture(
      prefix: "sync_int_fail", rejectAgent: true)
    defer {
      try? touchFlag(atPath: paths.connGo)
      try? touchFlag(atPath: paths.syncGo)
      Support.shutdown(hub)
    }

    _ = hub.interrupt()
    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    try touchFlag(atPath: paths.syncGo)

    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false },
      timeout: Support.timeout, "中断後の収束失敗時は旧モード接続のみ解放する")
    XCTAssertTrue(
      holds(for: 0.15) {
        self.readLinesIfPresent(atPath: paths.promptLog).isEmpty
          && Support.outcomeCount(in: hub, sessionId: "s1") == s1Outcomes
      }, "中断後の収束失敗では親へ偽の childFailed を送らず再起動も起きない")
    XCTAssertFalse(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed
      })
  }

  private struct SyncInterruptPaths {
    let connGo, syncGo, promptLog: String
  }

  private func setupPreTurnSyncInterruptFixture(
    prefix: String, rejectAgent: Bool
  ) throws -> (HarnessHub, SyncInterruptPaths) {
    let dir = TestScratch.caseDir
    let connIn = dir.appendingPathComponent("\(prefix)-conn.in").path
    let connGo = dir.appendingPathComponent("\(prefix)-conn.go").path
    let syncIn = dir.appendingPathComponent("\(prefix)-sync.in").path
    let syncGo = dir.appendingPathComponent("\(prefix)-sync.go").path
    let promptLog = dir.appendingPathComponent("\(prefix)-prompt.log").path

    let rootCmd = try makeApprovalStubCommand(named: "\(prefix)_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "\(prefix)_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        rejectModes: rejectAgent ? ["agent"] : [],
        gateMode: "agent", gateEnteredPath: syncIn, gateReleasePath: syncGo,
        gateConnectEnteredPath: connIn, gateConnectReleasePath: connGo,
        promptLogPath: promptLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "sync-child", source: .user), instructions: "s"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    Support.assignRoles(hub, ["sync-child": Support.fake(.codex)])
    hub.submitHuman("spawn:sync-child:info")
    pumpMain(until: { FileManager.default.fileExists(atPath: connIn) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.auto) }, .switched(.auto))
    try touchFlag(atPath: connGo)
    pumpMain(until: { FileManager.default.fileExists(atPath: syncIn) }, timeout: Support.timeout)
    return (hub, SyncInterruptPaths(connGo: connGo, syncGo: syncGo, promptLog: promptLog))
  }
}
