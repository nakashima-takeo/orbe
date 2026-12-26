import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testFirstSubmitFallsBackToChainWithoutOverwritingManualSelection() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: twoCLISettings())
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let config = wc.harnessConfigStore
    try config.recordManualSelection(kind: .claude, model: "fake-small")
    try config.setPoolReserved(true, kind: .claude, poolId: HarnessQuotaPool.claudeBasePoolId)
    try config.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "fake-large")], scope: .global)
    let (body, stream) = try launchDraft(in: wc)
    XCTAssertEqual(body.draftConfig?.kind, .claude, "温存中でも直近の手動選択をそのまま初期選択にする")
    XCTAssertEqual(body.draftConfig?.model, "fake-small")

    stream.composer.updateDraftFromUser("!say fallback-input")
    stream.submitComposer()
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "退避先で接続して初回入力を送る")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(hub.rootSession.currentModel, "fake-large")
    XCTAssertEqual(
      config.lastManualSelection(), HarnessManualSelection(kind: .claude, model: "fake-small"),
      "退避先の接続は直近の手動選択を書き換えない")
    XCTAssertNil(config.lastManualModel(for: .codex))
  }

  func testAllCandidatesUnavailableKeepsDraftWithBannerUntilReservationIsReleased() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: twoCLISettings())
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let config = wc.harnessConfigStore
    try config.recordManualSelection(kind: .claude, model: "fake-small")
    try config.setPoolReserved(true, kind: .claude, poolId: HarnessQuotaPool.claudeBasePoolId)
    try config.setPoolReserved(true, kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId)
    try config.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "fake-large")], scope: .global)
    let (body, stream) = try launchDraft(in: wc)

    stream.composer.updateDraftFromUser("全候補不可で送る依頼")
    stream.submitComposer()
    XCTAssertFalse(body.isConnecting)
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "ACP プロセスを起動しない")
    guard case .draft(let banner?) = stream.screenMode else {
      return XCTFail("ドラフトのまま上端にバナーを出す: \(stream.screenMode)")
    }
    XCTAssertEqual(banner.primaryAction, .selectModel)
    XCTAssertEqual(banner.secondaryActions, [.openUsagePopover])
    XCTAssertEqual(stream.composer.draft, "全候補不可で送る依頼")
    XCTAssertEqual(body.draftConfig?.kind, .claude)

    try config.setPoolReserved(false, kind: .codex, poolId: HarnessQuotaPool.codexBasePoolId)
    pumpMain(until: { stream.screenMode == .draft(banner: nil) }, "温存の解除でバナーを外す")
    XCTAssertNil(body.connectFailure)
    XCTAssertEqual(stream.composer.draft, "全候補不可で送る依頼")
    XCTAssertEqual(body.draftConfig?.kind, .claude, "バナーの解除で選択中の CLI を変えない")
  }

  func testAllCandidatesUnavailableBannerClearsAtRecoveryTime() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: twoCLISettings())
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let usage = wc.harnessRuntime.usageStore
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    usage.now = { clock }
    let recoveryAt = clock.addingTimeInterval(3_600)
    let elapsed = AsyncGate()
    let scheduler = wc.harnessRuntime.fallbackRecoveryScheduler
    scheduler.sleep = { _ in
      guard await elapsed.wait() else { throw CancellationError() }
    }
    let config = wc.harnessConfigStore
    try config.recordManualSelection(kind: .claude, model: "fake-small")
    try config.setPoolReserved(true, kind: .claude, poolId: HarnessQuotaPool.claudeBasePoolId)
    try config.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "fake-large")], scope: .global)
    usage.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-large", sessionModelHints: nil,
        detail: HarnessTurnQuotaExceeded(
          poolId: HarnessQuotaPool.codexBasePoolId, meterId: nil, resetsAt: recoveryAt,
          rateLimit: nil, source: .acpError)))
    let (body, stream) = try launchDraft(in: wc)

    stream.composer.updateDraftFromUser("回復待ちの依頼")
    stream.submitComposer()
    guard case .draft(let banner?) = stream.screenMode else {
      return XCTFail("全候補不可のバナー: \(stream.screenMode)")
    }
    guard case .remaining(let resetsAt, _, _) = banner.message else {
      return XCTFail("残り時間付きの文言: \(banner.message)")
    }
    XCTAssertEqual(resetsAt, recoveryAt, "残り時間は最短回復時刻から数える")
    XCTAssertEqual(scheduler.scheduledAt, recoveryAt)
    pumpMain(until: { elapsed.hasEntered }, "回復時刻の再評価を予約する")

    clock = recoveryAt.addingTimeInterval(HarnessFallbackRecoveryScheduler.margin)
    elapsed.release()
    pumpMain(until: { stream.screenMode == .draft(banner: nil) }, "回復時刻の到来でバナーを外す")
    XCTAssertNil(body.connectFailure)
    XCTAssertNil(scheduler.scheduledAt, "回復した後は再評価を予約しない")
    XCTAssertEqual(stream.composer.draft, "回復待ちの依頼")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "回復しても利用者の送信なしに接続しない")
  }

  func testUsageReserveToggleWritesDatabaseAndGearOpensFallbackSettings() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: twoCLISettings())
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    wc.applySetting(
      SettingChange(SettingKeys.harnessFallbackThreshold, .percent85), scope: .workspace)
    let reader = wc.makeHarnessFallbackPolicyReader(for: tab)
    XCTAssertEqual(reader.conditions.threshold, .percent85, "タブの workspace の実効値を読む")
    XCTAssertTrue(reader.canEditReserve())

    let before = reader.revision
    reader.setReserved(true, HarnessQuotaPoolKey(kind: .codex, poolId: "codex"))
    XCTAssertTrue(wc.harnessConfigStore.isPoolReserved(kind: .codex, poolId: "codex"))
    XCTAssertTrue(reader.isReserved(kind: .codex, poolId: "codex"))
    XCTAssertGreaterThan(reader.revision, before, "温存の変更でフッター帯・⌘M の購読リビジョンが進む")
    reader.setReserved(false, HarnessQuotaPoolKey(kind: .codex, poolId: "codex"))
    XCTAssertFalse(wc.harnessConfigStore.isPoolReserved(kind: .codex, poolId: "codex"))

    reader.openSettings()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    XCTAssertTrue(palette.activeSubpalette is HarnessFallbackSubpaletteController)
    XCTAssertEqual(palette.values.scope, .workspace, "workspace が切替条件を上書きしていれば workspace スコープで開く")
  }

  private func twoCLISettings() -> SettingsLayer {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    return global
  }
}
