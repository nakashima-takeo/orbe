import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 失敗子隔離の非同期クローズ回収保証（#5）・`connectionToken`/`pumpTask` 世代保護（#6）・
/// 親失敗時の `valueMismatch` 逸脱子ロールバックと親復帰不能フェイルセーフ（#8）・
/// 事前候補検査の親限定化（#33）を守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 失敗子隔離の非同期クローズ中に `hub.shutdown()` が重なってもプロセス回収完了まで待機し、
  /// 旧トークン／旧 `pumpTask` の隔離解放は再接続中 `.connecting` や再接続済み `.ready` 接続を破壊しない。
  func testChildIsolationAsyncCloseBlocksShutdownAndTokenGuardProtectsNewConnection() throws {
    try verifyShutdownWaitsForChildIsolationAsyncClose()
    try verifyIsolateConnectionGuardsAgainstStaleTokenAndPump()
  }

  /// 親の切替失敗時に `valueMismatch`（サイレントクランプ）で旧ポリシー外へ逸脱した子もロールバック対象となり、
  /// 復帰成功子は継続・復帰失敗子は隔離され、親自身も逸脱後に旧ポリシー復帰不能なら致命終了する。
  func testParentFailureRollsBackValueMismatchChildrenAndFailsClosedWhenRootCannotRecover() throws {
    try verifyValueMismatchRollbackForRootAndChildren()
    try verifyUnrecoverableRootValueMismatchTriggersFatalShutdown()
  }

  /// 事前候補検査は親に限定され、親対応＋稼働子候補不在（`agy` `default` のみ子の `.never` → `.auto`）では
  /// 親が成功確定して非対応子のみ隔離され、親失敗時は候補不在の子も無傷で接続維持される。
  func testPreflightLimitedToRootIsolatesUnsupportedChildOnlyOnRootSuccess() throws {
    try verifyStricteningToAutoSucceedsOnRootAndIsolatesDefaultOnlyAgyChild()
    try verifyRootFailureKeepsUnsupportedChildIntact()
  }

  // MARK: - #5 / #6 Helpers

  private func verifyShutdownWaitsForChildIsolationAsyncClose() throws {
    let dir = TestScratch.caseDir
    let pidPath = dir.appendingPathComponent("iso-close-child.pid").path
    let termFlag = dir.appendingPathComponent("iso-close-term.flag").path
    let allowExit = dir.appendingPathComponent("iso-close-allow.flag").path
    let neverFlag = dir.appendingPathComponent("iso-close-never.flag").path

    let rootCmd = try makeApprovalStubCommand(named: "ic_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "ic_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["agent-full-access"],
        pidPath: pidPath, termFlagPath: termFlag, allowExitPath: allowExit))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "slow", source: .user), instructions: "s"))

    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider, processTiming: longKill, cancelGrace: 0.1))
    var childPid: pid_t = 0
    defer {
      try? touchFlag(atPath: neverFlag)
      try? touchFlag(atPath: allowExit)
      if childPid > 0 { _ = kill(childPid, SIGKILL) }
      Support.shutdown(hub)
    }

    Support.assignRoles(hub, ["slow": Support.fake(.codex)])

    hub.submitHuman("spawn:slow:wait-flag:\(neverFlag)")
    childPid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    let childSession = try XCTUnwrap(hub.sessionById["s2"])

    // cancelGrace 超過後に closeConnection が allowExit 待ちへ入るのを待ってから hub.shutdown() を重ねる。
    Task { @MainActor in _ = await hub.setApprovalPolicy(.never) }
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: termFlag) && childSession.process == .closing
      },
      timeout: Support.timeout, "失敗子の非同期 closeConnection 待機へ入る")

    var shutdownDone = false
    Task { @MainActor in
      await hub.shutdown()
      shutdownDone = true
    }
    XCTAssertTrue(
      holds(for: 0.15) { !shutdownDone && childSession.isAdapterInUse },
      "失敗子隔離の非同期 closeConnection 完了前に hub.shutdown() が戻らない")

    try touchFlag(atPath: allowExit)
    pumpMain(until: { shutdownDone }, timeout: Support.timeout, "子プロセス回収完了で shutdown が復帰する")
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(childPid))
    XCTAssertFalse(childSession.isAdapterInUse)
  }

  private func verifyIsolateConnectionGuardsAgainstStaleTokenAndPump() throws {
    let dir = TestScratch.caseDir
    let connIn = dir.appendingPathComponent("tok-conn.in").path
    let connGo = dir.appendingPathComponent("tok-conn.go").path
    let exitFlag = dir.appendingPathComponent("tok-exit.flag").path
    let holdFlag = dir.appendingPathComponent("tok-hold.flag").path
    try touchFlag(atPath: connGo)

    let rootCmd = try makeApprovalStubCommand(named: "tok_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "tok_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        gateConnectEnteredPath: connIn, gateConnectReleasePath: connGo))

    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "w", source: .user), instructions: "w"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: connGo)
      try? touchFlag(atPath: exitFlag)
      try? touchFlag(atPath: holdFlag)
      Support.shutdown(hub)
    }

    Support.assignRoles(hub, ["w": Support.fake(.codex)])

    hub.submitHuman("spawn:w:wait-flag:\(exitFlag)|exit")
    pumpMain(
      until: { hub.sessionById["s2"]?.turn != nil && hub.sessionById["s2"]?.pumpTask != nil },
      timeout: Support.timeout)
    let child = try XCTUnwrap(hub.sessionById["s2"])
    let oldToken = child.connectionToken
    let oldPump = child.pumpTask

    // 旧接続を終了させてから、2 回目の再接続を .connecting で止める。
    try touchFlag(atPath: exitFlag)
    pumpMain(until: { child.process == .none && child.connection == nil }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    try? FileManager.default.removeItem(atPath: connIn)
    try? FileManager.default.removeItem(atPath: connGo)

    hub.submitHuman("resume:s2:wait-flag:\(holdFlag)")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: connIn) && child.process == .connecting },
      timeout: Support.timeout, "子が新トークンで .connecting 状態に入る")

    // 旧トークン・旧 pump に対する隔離解放が走っても .connecting を .none へ破壊しない。
    try Support.awaitMain {
      await child.isolateConnection(
        expectedToken: oldToken, expectedPump: oldPump, cancelGrace: 0.05)
    }
    XCTAssertEqual(child.process, .connecting, "旧トークンの隔離は .connecting を破壊しない")

    // 再接続完了（新トークン .ready・進行中ターンあり）後も旧トークンの隔離で新接続を誤切断しない。
    try touchFlag(atPath: connGo)
    pumpMain(until: { child.process == .ready && child.turn != nil }, timeout: Support.timeout)
    let newToken = child.connectionToken
    XCTAssertNotEqual(newToken, oldToken)
    try Support.awaitMain {
      await child.isolateConnection(
        expectedToken: oldToken, expectedPump: oldPump, cancelGrace: 0.05)
    }
    XCTAssertEqual(child.process, .ready, "旧トークンの隔離は再接続済み新接続を誤切断しない")
    XCTAssertEqual(child.connectionToken, newToken)

    try touchFlag(atPath: holdFlag)
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 2)
  }

  // MARK: - #8 Helpers

  private func verifyValueMismatchRollbackForRootAndChildren() throws {
    let dir = TestScratch.caseDir
    let rootLog = dir.appendingPathComponent("vm-root.log").path
    let goodLog = dir.appendingPathComponent("vm-good.log").path

    let rootCmd = try makeApprovalStubCommand(
      named: "vm_root",
      config: ApprovalStubConfig(
        clampModes: ["bypassPermissions": "acceptEdits"], modeLogPath: rootLog))
    let goodChildCmd = try makeApprovalStubCommand(
      named: "vm_good",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        clampModes: ["agent-full-access": "agent"], modeLogPath: goodLog))
    // agy 子は auto 要求で候補外 plan へクランプされ、残候補と旧 default 復帰も拒否されて隔離対象になる。
    let badChildCmd = try makeApprovalStubCommand(
      named: "vm_bad",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits", "plan"], initialMode: "default",
        rejectModes: ["accept-edits", "default"], clampModes: ["auto": "plan"]))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "good", source: .user), instructions: "g"))
    provider.registerRole(.init(identity: .init(name: "bad", source: .user), instructions: "b"))

    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask,
        launcher: { $0 == .claude ? rootCmd : ($0 == .codex ? goodChildCmd : badChildCmd) },
        contextProvider: provider, onFatal: { fatalReason = $0 }))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["good": Support.fake(.codex), "bad": Support.fake(.agy)])

    hub.submitHuman("spawn:good:ask:g-q\nspawn:bad:ask:b-q")
    pumpMain(until: { hub.inquiries.count == 2 }, timeout: Support.timeout)

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("親 valueMismatch 時は rejected: \(res)") }
    XCTAssertNil(fatalReason, "親が旧ポリシー復帰に成功すれば致命終了しない")
    XCTAssertEqual(hub.approvalPolicy, .ask)
    XCTAssertEqual(readLinesIfPresent(atPath: rootLog), ["bypassPermissions", "default"])
    XCTAssertEqual(readLinesIfPresent(atPath: goodLog), ["agent-full-access", "workspace-write"])
    XCTAssertTrue(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected, "復帰成功子は継続する")
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s3")).isConnected, "復帰失敗子は隔離される")
    XCTAssertTrue(
      hub.entries(forSession: "s3").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected && e.policy == .ask }
        return false
      })
  }

  private func verifyUnrecoverableRootValueMismatchTriggersFatalShutdown() throws {
    // 親が bypassPermissions → acceptEdits へ逸脱し、旧 default 復帰も拒否されると致命終了へ合流する。
    let fatalRootCmd = try makeApprovalStubCommand(
      named: "vm_fatal_root",
      config: ApprovalStubConfig(
        rejectModes: ["default"], clampModes: ["bypassPermissions": "acceptEdits"]))
    var fatalReason: String?
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { _ in fatalRootCmd }, onFatal: { fatalReason = $0 }))
    defer { Support.shutdown(hub) }

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("親復帰不能時は rejected: \(res)") }
    pumpMain(until: { fatalReason != nil }, timeout: Support.timeout, "親復帰不能時は致命終了へ合流する")
    XCTAssertTrue(hub.isClosing)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected && e.policy == .ask }
        return false
      }, "親復帰不能時の拒否履歴が記録される")
  }

  // MARK: - #33 Helpers

  private func verifyStricteningToAutoSucceedsOnRootAndIsolatesDefaultOnlyAgyChild() throws {
    let rootCmd = try makeApprovalStubCommand(named: "p33_root_ok", config: ApprovalStubConfig())
    let agyDefaultOnly = try makeApprovalStubCommand(
      named: "p33_agy_def", config: ApprovalStubConfig(modes: ["default"], initialMode: "default"))
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "agy-def", source: .user), instructions: "a")
    )

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .never, launcher: { $0 == .claude ? rootCmd : agyDefaultOnly },
        contextProvider: provider))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["agy-def": Support.fake(.agy)])

    hub.submitHuman("spawn:agy-def:ask:q1")
    pumpMain(until: { hub.inquiries.count == 1 }, timeout: Support.timeout)

    // .never → .auto 引き下げ時、agy 子が .auto 候補を持たなくても親が .auto へ成功確定し子のみ隔離。
    let res = try Support.awaitMain { await hub.setApprovalPolicy(.auto) }
    XCTAssertEqual(res, .switched(.auto))
    XCTAssertEqual(hub.approvalPolicy, .auto)
    XCTAssertFalse(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected)
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected && e.policy == .auto }
        return false
      })
  }

  private func verifyRootFailureKeepsUnsupportedChildIntact() throws {
    let rootRejectAuto = try makeApprovalStubCommand(
      named: "p33_root_rej",
      config: ApprovalStubConfig(rejectModes: ["auto", "acceptEdits"]))
    let agyDefaultOnly = try makeApprovalStubCommand(
      named: "p33_agy_keep", config: ApprovalStubConfig(modes: ["default"], initialMode: "default"))
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(
        identity: .init(name: "agy-def", source: .user), instructions: "a")
    )

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .never, launcher: { $0 == .claude ? rootRejectAuto : agyDefaultOnly },
        contextProvider: provider))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["agy-def": Support.fake(.agy)])

    hub.submitHuman("spawn:agy-def:ask:q-keep")
    pumpMain(until: { hub.inquiries.count == 1 }, timeout: Support.timeout)

    // 親の切替が失敗したときは、事前候補を持たない子も隔離されず無傷で接続維持する。
    let res = try Support.awaitMain { await hub.setApprovalPolicy(.auto) }
    guard case .rejected = res else { return XCTFail("親失敗時は rejected: \(res)") }
    XCTAssertEqual(hub.approvalPolicy, .never)
    XCTAssertTrue(try XCTUnwrap(hub.sessionSnapshot(id: "s2")).isConnected, "親失敗時は非対応子を隔離しない")
    XCTAssertFalse(
      hub.entries(forSession: "s2").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      }, "親失敗時に非対応子へ拒否履歴を記録しない")
  }
}
