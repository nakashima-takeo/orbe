import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス実行エンジンのマルチエージェント承認ポリシー整合境界——
/// 親失敗時の子ロールバック＆復帰失敗子隔離、親成功・子失敗時の `cancelGrace` 超過強制切断順序
/// （`.outcome(.failed)` → `.released(exited: false)`）と隔離サブツリー配下の孫許可保護、
/// ターン開始前収束の失敗隔離・動的切替との並行排他、待機中新規 `.ready` 子収束を守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// 親の動的切替失敗時は会話ポリシーを戻し、先行成功子へ旧ポリシーへのロールバック RPC を送信する。
  /// ロールバック成功子は稼働継続し、ロールバック失敗子は隔離される。
  func testParentFailureRollsBackChildrenAndIsolatesRollbackFailure() throws {
    let rootCmd = try makeApprovalStubCommand(
      named: "rb_root", config: ApprovalStubConfig(rejectModes: ["bypassPermissions"]))
    let goodChildCmd = try makeApprovalStubCommand(
      named: "rb_good",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write"))
    // badChild は初回 workspace-write(起動時省略)→agent-full-access(成功)→復帰 workspace-write(1 回目)で拒否。
    let badChildCmd = try makeApprovalStubCommand(
      named: "rb_bad",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default",
        rejectModeOnCall: ["default": 1]))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "good", source: .user), instructions: "g"))
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "bad", source: .user), instructions: "b"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask,
        launcher: { kind in
          switch kind {
          case .claude: rootCmd
          case .codex: goodChildCmd
          case .agy: badChildCmd
          }
        },
        contextProvider: provider))
    defer { Support.shutdown(hub) }
    Support.assignRoles(hub, ["good": Support.fake(.codex), "bad": Support.fake(.agy)])

    // 2 子を同時に質問待ちにして接続維持させた状態で .never 切替を実行する。
    hub.submitHuman("spawn:good:ask:g-q\nspawn:bad:ask:b-q")
    pumpMain(until: { hub.inquiries.count == 2 }, timeout: Support.timeout)

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    guard case .rejected = res else { return XCTFail("親失敗時は rejected: \(res)") }
    XCTAssertEqual(hub.approvalPolicy, .ask, "親失敗時は会話ポリシーを変更しない")

    let goodSnap = try XCTUnwrap(hub.sessionSnapshot(id: "s2"))
    let badSnap = try XCTUnwrap(hub.sessionSnapshot(id: "s3"))
    XCTAssertTrue(goodSnap.isConnected, "ロールバック成功子は接続と稼働を維持する")
    XCTAssertFalse(badSnap.isConnected, "ロールバック失敗子は旧モード不整合を防ぐため隔離・解放される")
    XCTAssertTrue(
      hub.entries(forSession: "s3").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      })
  }

  /// 親成功・子失敗時の `.never` 昇格では、`session/cancel` に応答しない失敗子 `s2` が `cancelGrace` 超過で
  /// 強制切断されても `.outcome(.failed)`（元の適用失敗理由保持）→ `.released(exited: false)` の順で確定し、
  /// 親へ `.childFailed` を配信しつつ、配下の孫 `s3` の保留許可は自動許可せず取消にする。
  func testParentSuccessIsolatesFailedChildWithOutcomeBeforeReleaseAndProtectsDescendant() throws {
    let permLog = TestScratch.caseDir.appendingPathComponent("iso-desc-perm.log").path
    let neverFlag = TestScratch.caseDir.appendingPathComponent("iso-never-set.flag").path
    let rootCmd = try makeApprovalStubCommand(named: "iso_root", config: ApprovalStubConfig())
    let failChildCmd = try makeApprovalStubCommand(
      named: "iso_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["agent-full-access"]))
    let grandChildCmd = try makeApprovalStubCommand(
      named: "iso_grand",
      config: ApprovalStubConfig(
        modes: ["default", "auto", "accept-edits"], initialMode: "default",
        permLogPath: permLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "mid", source: .user), instructions: "m"))
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "leaf", source: .user), instructions: "l"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask,
        launcher: { kind in
          switch kind {
          case .claude: rootCmd
          case .codex: failChildCmd
          case .agy: grandChildCmd
          }
        },
        contextProvider: provider, cancelGrace: 0.2))
    defer {
      try? touchFlag(atPath: neverFlag)
      Support.shutdown(hub)
    }

    // s1 → s2（cancel 無応答の wait-flag で cancelGrace 超過強制切断経路を通す）→ s3（保留許可待ち）。
    Support.assignRoles(hub, ["mid": Support.fake(.codex), "leaf": Support.fake(.agy)])
    hub.submitHuman("spawn:mid:spawn:leaf:perm:grand-perm:allow_once|wait-flag:\(neverFlag)")
    _ = try Support.waitForPermission(in: hub, title: "grand-perm", sessionId: "s3")

    let res = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(res, .switched(.never))
    assertForceIsolatedChildOrderAndDescendantProtection(hub: hub, permLog: permLog)
  }

  /// 旧世代のまま接続完了した子がターン開始直前の承認ポリシー収束 RPC を拒否された場合、
  /// 旧モードでプロンプトを実行せず `.approvalPolicy(.rejected)` を記録して切断・親へ `.childFailed` を配信する。
  func testPreTurnApprovalSyncFailureIsolatesChildWithoutRunningTurn() throws {
    let connectIn = TestScratch.caseDir.appendingPathComponent("sync-fail-conn.in").path
    let connectGo = TestScratch.caseDir.appendingPathComponent("sync-fail-conn.go").path
    let childPromptLog = TestScratch.caseDir.appendingPathComponent("sync-fail-prompt.log").path

    let rootCmd = try makeApprovalStubCommand(named: "sync_fail_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "sync_fail_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write", rejectModes: ["agent-full-access"],
        gateConnectEnteredPath: connectIn, gateConnectReleasePath: connectGo,
        promptLogPath: childPromptLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "sync-fail", source: .user), instructions: "f"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: connectGo)
      Support.shutdown(hub)
    }

    Support.assignRoles(hub, ["sync-fail": Support.fake(.codex)])

    hub.submitHuman("spawn:sync-fail:info")
    pumpMain(until: { FileManager.default.fileExists(atPath: connectIn) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.never) }, .switched(.never))

    // 接続完了後のターン開始前収束で agent-full-access が拒否され、プロンプト未実行のまま隔離される。
    try touchFlag(atPath: connectGo)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    pumpMain(
      until: { hub.sessionById["s2"]?.process == HarnessProcessState.none },
      timeout: Support.timeout, "収束失敗子の接続解放が完了する")
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.isConnected, false)
    XCTAssertTrue(
      readLinesIfPresent(atPath: childPromptLog).isEmpty,
      "収束失敗時は旧モードのままプロンプトを実行しない")
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      }, "収束失敗子へ .approvalPolicy(.rejected) を記録する")
    XCTAssertTrue(
      hub.entries(forSession: "s2").contains {
        if case .released(exited: false) = $0 { return true }
        return false
      })
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed && $0.summary.contains("s2")
      }, "収束失敗後に親へ .childFailed が配信され待ちが解ける")
  }

  /// 待機中に新規接続完了した未同期子が排他区間内で最新世代へ収束されること、および
  /// ターン開始前収束（`syncApprovalPolicyBeforeTurnIfNeeded`）実行中に動的切替が重なっても
  /// 並行 RPC にならず直列完了し旧モード巻き戻りも誤隔離も起きないことを検証する。
  func testDynamicSwitchConvergesNewlyReadyChildAndSerializesWithPreTurnSync() throws {
    try verifyNewlyReadyChildConvergesInsideCriticalSection()
    try verifyPreTurnSyncSerializesWithDynamicSwitch()
  }

  // MARK: - Helpers

  private func assertForceIsolatedChildOrderAndDescendantProtection(
    hub: HarnessHub, permLog: String
  ) {
    pumpMain(
      until: { self.readLinesIfPresent(atPath: permLog).contains("grand-perm:cancelled") },
      timeout: Support.timeout, "隔離サブツリー配下の孫許可は .selected ではなく cancelled になる")
    XCTAssertFalse(
      hub.entries(forSession: "s3").contains {
        if case .autoApproved = $0 { return true }
        return false
      }, "隔離されるサブツリーの孫へ .autoApproved を記録してはならない")

    // 強制切断経由でも .outcome(.failed(元の拒否理由)) → .released(exited: false) の順序と親への報告を保つ。
    let s2Entries = hub.entries(forSession: "s2")
    let failedIdx = s2Entries.firstIndex {
      if case .outcome(.failed(reason: let reason, waits: _, fallbackExhausted: _)) = $0 {
        return reason.contains("rejected:agent-full-access")
      }
      return false
    }
    let releasedIdx = s2Entries.firstIndex {
      if case .released(exited: false) = $0 { return true }
      return false
    }
    XCTAssertNotNil(failedIdx, "cancelGrace 超過強制切断でも元の適用失敗理由で .outcome(.failed) が確定する")
    XCTAssertNotNil(releasedIdx, "強制切断後に .released(exited: false) が記録される")
    if let failedIdx, let releasedIdx {
      XCTAssertLessThan(failedIdx, releasedIdx, "隔離時は .outcome(.failed) が .released より先に記録される")
    }
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.isConnected, false)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertTrue(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
        $0.kind == .childFailed && $0.summary.contains("s2")
      }, "強制切断隔離後に親へ .childFailed が配信される")
  }

  private func verifyNewlyReadyChildConvergesInsideCriticalSection() throws {
    let rootEntered = TestScratch.caseDir.appendingPathComponent("conv-root.in").path
    let rootRelease = TestScratch.caseDir.appendingPathComponent("conv-root.go").path
    let childConnectIn = TestScratch.caseDir.appendingPathComponent("conv-child.in").path
    let childConnectGo = TestScratch.caseDir.appendingPathComponent("conv-child.go").path
    let childPromptLog = TestScratch.caseDir.appendingPathComponent("conv-child-prompt.log").path

    let rootCmd = try makeApprovalStubCommand(
      named: "conv_root",
      config: ApprovalStubConfig(
        gateMode: "bypassPermissions", gateEnteredPath: rootEntered, gateReleasePath: rootRelease))
    let childCmd = try makeApprovalStubCommand(
      named: "conv_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        gateConnectEnteredPath: childConnectIn, gateConnectReleasePath: childConnectGo,
        promptLogPath: childPromptLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "delayed", source: .user), instructions: "d"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: rootRelease)
      try? touchFlag(atPath: childConnectGo)
      Support.shutdown(hub)
    }

    // 子 s2 の接続開始（旧 .ask スナップショット）で止めた状態で、親の .never 切替を開始する。
    Support.assignRoles(hub, ["delayed": Support.fake(.codex)])
    hub.submitHuman("spawn:delayed:info")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: childConnectIn) }, timeout: Support.timeout)

    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: rootEntered) }, timeout: Support.timeout)

    // 切替待機中に s2 の接続を完了させる（旧世代のまま .ready になるが runPump はゲートされる）。
    try touchFlag(atPath: childConnectGo)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == true }, timeout: Support.timeout)
    XCTAssertTrue(readLinesIfPresent(atPath: childPromptLog).isEmpty, "切替中は新規 .ready 子もターン開始しない")

    // 親 RPC を解放 → 同一排他区間内で s2 も agent-full-access へ収束してからターン開始する。
    try touchFlag(atPath: rootRelease)
    pumpMain(until: { switchRes == .switched(.never) }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    XCTAssertEqual(
      readLinesIfPresent(atPath: childPromptLog), ["agent-full-access"],
      "待機中新規 .ready 子は旧モードで走らず最新 .never に収束してからターン開始する")
  }

  private func verifyPreTurnSyncSerializesWithDynamicSwitch() throws {
    let connectIn = TestScratch.caseDir.appendingPathComponent("b1-conn.in").path
    let connectGo = TestScratch.caseDir.appendingPathComponent("b1-conn.go").path
    let syncIn = TestScratch.caseDir.appendingPathComponent("b1-sync.in").path
    let syncGo = TestScratch.caseDir.appendingPathComponent("b1-sync.go").path
    let childModeLog = TestScratch.caseDir.appendingPathComponent("b1-mode.log").path
    let childPromptLog = TestScratch.caseDir.appendingPathComponent("b1-prompt.log").path

    let rootCmd = try makeApprovalStubCommand(named: "b1_root", config: ApprovalStubConfig())
    let childCmd = try makeApprovalStubCommand(
      named: "b1_child",
      config: ApprovalStubConfig(
        modes: ["workspace-write", "agent", "agent-full-access"],
        initialMode: "workspace-write",
        gateMode: "agent", gateEnteredPath: syncIn, gateReleasePath: syncGo,
        gateConnectEnteredPath: connectIn, gateConnectReleasePath: connectGo,
        modeLogPath: childModeLog, promptLogPath: childPromptLog))

    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "sync-child", source: .user), instructions: "s"))

    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .ask, launcher: { $0 == .claude ? rootCmd : childCmd },
        contextProvider: provider))
    defer {
      try? touchFlag(atPath: connectGo)
      try? touchFlag(atPath: syncGo)
      Support.shutdown(hub)
    }

    // 1. 子が .ask(rev 0) スナップショットで接続中（未 .ready）の間に、親を .auto(rev 1) へ進める。
    Support.assignRoles(hub, ["sync-child": Support.fake(.codex)])
    hub.submitHuman("spawn:sync-child:info")
    pumpMain(until: { FileManager.default.fileExists(atPath: connectIn) }, timeout: Support.timeout)
    XCTAssertEqual(try Support.awaitMain { await hub.setApprovalPolicy(.auto) }, .switched(.auto))

    // 2. 子の接続を完了させると appliedApprovalRevision(0) != rev(1) のためターン前収束（agent）で停止する。
    try touchFlag(atPath: connectGo)
    pumpMain(until: { FileManager.default.fileExists(atPath: syncIn) }, timeout: Support.timeout)

    // 3. ターン前収束 RPC の最中に .never(rev 2) 切替を呼んでも、子へ並行 RPC を飛ばさず完了を待つ。
    var switchRes: HarnessSetApprovalPolicyResult?
    Task { @MainActor in switchRes = await hub.setApprovalPolicy(.never) }
    pumpMain(until: { hub.isApprovalPolicySwitching }, timeout: Support.timeout)
    XCTAssertTrue(
      holds(for: 0.15) {
        switchRes == nil && self.readLinesIfPresent(atPath: childModeLog) == ["agent"]
      },
      "ターン前収束の完了前に動的切替の 2 本目 RPC を並行送信しない")

    // 4. ターン前収束を解放 → 直列で .never 適用され、旧モード巻き戻りも誤隔離も起きず最新モードで完走する。
    try touchFlag(atPath: syncGo)
    pumpMain(until: { switchRes == .switched(.never) }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    XCTAssertEqual(readLinesIfPresent(atPath: childModeLog), ["agent", "agent-full-access"])
    XCTAssertEqual(
      readLinesIfPresent(atPath: childPromptLog), ["agent-full-access"],
      "旧モードへ巻き戻らず最新の agent-full-access でターンを完走する")
    XCTAssertFalse(
      hub.entries(forSession: "s2").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      },
      "正常収束した子を誤隔離・拒否記録しない")
  }
}
