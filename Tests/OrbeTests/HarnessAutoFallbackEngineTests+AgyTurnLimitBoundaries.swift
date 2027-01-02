import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testInitialQuotaStatusDoesNotRejectFreshDraftFirstManualRetry() throws {
    let status =
      #"{"pools":[{"poolId":"gemini","state":"exhausted","meters":["#
      + #"{"meterId":"primary","usedPercent":100,"window":"PT5H"}]}]}"#
    let log = HarnessPromptLog()
    let runtime = try runtimeForLimit(
      unprobeable(
        log, extra: ["--add-model", "gemini-pro", "--initial-quota", "--quota-json", status]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let workspace = UUID()
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let first = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, model: "gemini-pro")
    let policy = runtime.fallbackPolicyContext(
      settings: settings, adapterStatuses: runtime.inspectAdapters(settings: settings),
      cwd: first.cwd)
    let retryLimit = try XCTUnwrap(
      HarnessFallbackEvaluator.evaluate(kind: .agy, model: "gemini-pro", policy: policy).retryLimit)

    let second = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, model: "gemini-pro")
    second.submitHuman("!say 初回手動再試行", retryLimit: retryLimit)
    Support.waitForOutcomes(in: second, atLeast: 1)
    XCTAssertEqual(second.sessionSnapshot(id: "s1")?.kind, .agy)
    XCTAssertEqual(log.texts, ["!say 初回手動再試行"])
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(second.cwd)
    let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
      forModel: "gemini-pro", hints: .empty)
    XCTAssertEqual(summary?.isExhausted ?? false, false)
  }

  func testUnexhaustedStoreAgyPoolErrorsAreRecordedAsUnidentifiedLimitsAndStop() throws {
    for poolId in ["3p", "plan"] {
      let log = HarnessPromptLog(name: "unmatched-\(poolId)")
      let command = unprobeable(log, extra: ["--add-model", "gemini-pro"])
      let runtime = try runtimeForLimit(command)
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
      let workspace = UUID()
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "gemini-pro",
            launcher: runtime.makeAdapterLauncher { settings }))
      }
      let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
      world.installTimer(on: hub)
      hub.submitHuman("!prompt-error -32003 {\"poolId\":\"\(poolId)\"}")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
        return XCTFail("未記録の上限エラーは停止するべき (\(poolId))")
      }
      XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired], poolId)
      XCTAssertTrue(world.pendingTimers.isEmpty, poolId)
      XCTAssertEqual(log.models, ["gemini-pro"], poolId)
    }
  }

  private struct EmptyPriorityCase {
    let detail: String
    let model: String
    let usesSharedStore: Bool
  }

  func testEmptyingPrioritiesStopsManualRetryRequiredAgyInsteadOfAutoResending() throws {
    let cases = [
      EmptyPriorityCase(
        detail: #"{"poolId":"gemini"}"#, model: "gemini-pro", usesSharedStore: true),
      EmptyPriorityCase(detail: "{}", model: "fake-small", usesSharedStore: false),
    ]
    for item in cases {
      let log = HarnessPromptLog(name: "empty-stop-\(item.usesSharedStore)")
      let extra = item.usesSharedStore ? ["--add-model", item.model] : []
      let runtime = try runtimeForLimit(unprobeable(log, extra: extra))
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let chain = [Support.fake(.agy, item.model), Support.fake(.codex)]
      try runtime.configStore.setGlobalFallbackPriority(chain)
      let world = HarnessFallbackWorld(chain: chain)
      runtime.usageStore.now = { world.now }
      let hub = try HarnessAgyConversationCommands().open(
        in: runtime, workspace: UUID(), model: item.model)
      world.installTimer(on: hub)
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .codex, model: "fake-small", sessionModelHints: nil,
          detail: .init(
            poolId: "codex", meterId: "primary", resetsAt: world.now + 60, rateLimit: nil,
            source: .acpError)))
      hub.submitHuman("!say 作業中\n!prompt-error -32003 " + item.detail)
      pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
      let policy = runtime.fallbackLaunchContext(workspaceId: hub.workspaceId, preferredHub: hub)
        .policy
      let eval = HarnessFallbackEvaluator.evaluate(kind: .agy, model: item.model, policy: policy)
      XCTAssertEqual(eval.isLaunchable, !item.usesSharedStore, item.detail)
      XCTAssertEqual(eval.requiresManualRetry, item.usesSharedStore, item.detail)
      XCTAssertEqual(
        hub.rootSession.recoveryWait?.inProgressTurn?.unidentifiedLimits.isEmpty,
        item.usesSharedStore, item.detail)

      try runtime.configStore.setGlobalFallbackPriority([])
      Support.waitForOutcomes(in: hub, atLeast: 1)
      guard case .failed(_, _, let stopped?) = Probe.outcomes(hub).last else {
        return XCTFail("手動再試行必須の agy は自動再送せず停止するべき (\(item.detail))")
      }
      XCTAssertEqual(stopped.candidates.map(\.reason), [.manualRetryRequired], item.detail)
      XCTAssertEqual(log.models, [item.model], item.detail)
      XCTAssertFalse(Probe.isWaitingRecovery(hub), item.detail)
    }
  }

  func testContinuationCheckNotApplicableDoesNotFinishTurnWithDummyFailure() throws {
    let agyLog = HarnessPromptLog()
    let runtime = try runtimeForLimit(unprobeable(agyLog, extra: ["--add-model", "gemini-pro"]))
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([
      Support.fake(.codex), Support.fake(.agy, "gemini-pro"),
    ])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), kind: .codex)
    let adapter = try runtime.adapterResolver.resolveCommand(
      for: .agy, settings: runtime.effectiveSettingsForWorkspace(hub.workspaceId)
    ).inDirectory(hub.cwd)
    var didHold = false
    let observer = hub.addObserver { [weak hub] event in
      guard case .sessionsChanged = event, !didHold, let hub,
        hub.rootSession.kind == .agy
      else { return }
      didHold = true
      runtime.usageStore.handleSignal(
        .quotaExceeded(
          kind: .agy, model: "gemini-pro", sessionModelHints: nil,
          detail: .init(
            poolId: "gemini", meterId: "primary", resetsAt: Date().addingTimeInterval(3_600),
            rateLimit: nil, source: .acpError),
          agyAdapterCommand: adapter))
      hub.approvalPolicySwitchTarget = .auto
    }
    defer { hub.removeObserver(observer) }
    hub.submitHuman("!prompt-error-on codex/fake-small -32003 {}\n!say 完了")
    pumpMain(until: {
      hub.approvalPolicySwitchTarget == .auto && !hub.approvalPolicySwitchWaiters.isEmpty
    })
    try runtime.configStore.setGlobalFallbackPriority([])
    hub.approvalPolicySwitchTarget = nil
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("ダミー失敗ではなく通常送信して完了するべき: \(Probe.outcomes(hub))")
    }
    XCTAssertEqual(agyLog.models, ["gemini-pro"])
  }
}
