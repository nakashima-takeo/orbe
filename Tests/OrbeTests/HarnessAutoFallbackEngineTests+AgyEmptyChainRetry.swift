import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testEmptyChainOutdatedConnectedAgyAllowsFirstManualRetryAfterDeliveredStop() throws {
    let agyLog = HarnessPromptLog(name: "empty-chain-delivered-retry")
    let cmdA = unprobeable(agyLog, extra: ["--add-model", "gemini-pro"])
    let cmdB = unprobeable(
      HarnessPromptLog(name: "empty-chain-next-b"), extra: ["--add-model", "gemini-pro"])
    var currentCmd = cmdA
    let runtime = try runtimeForLimit(cmdA)
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = currentCmd
      return EffectiveSettings(layer)
    }
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    currentCmd = cmdB

    hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertNotNil(hub.rootExhaustedStopBanner)
    XCTAssertEqual(hub.pendingAgyRetry?.source, .stopped)

    hub.submitHuman("!say 初回手動再試行")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(agyLog.texts.count, 2)
    XCTAssertEqual(agyLog.texts.last, "!say 初回手動再試行")
  }

  func testEmptyChainContinuationStopAllowsFirstManualRetryEvenAfterCommandChanges() throws {
    let agyLog = HarnessPromptLog(name: "empty-chain-continuation-retry")
    let cmdA = unprobeable(agyLog, extra: ["--add-model", "gemini-pro"])
    let cmdB = unprobeable(
      HarnessPromptLog(name: "empty-chain-cont-next-b"), extra: ["--add-model", "gemini-pro"])
    var currentCmd = cmdA
    let runtime = try runtimeForLimit(cmdA)
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = currentCmd
      return EffectiveSettings(layer)
    }
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([])
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    let adapter = try XCTUnwrap(hub.rootSession.connection?.adapterCommand)
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "primary", resetsAt: nil, rateLimit: nil, source: .acpError),
        agyAdapterCommand: adapter))
    let budget = ActiveTurnBudget(
      originalDeliveries: [HarnessMessages.humanMessage("!say 継続")],
      turnStartCommittedCount: 0, startedAt: Date(), startedUptime: 0, hasProgress: false)
    hub.rootSession.pendingTurnContinuation = (budget, .recovered)
    let baseResolve = hub.recoveryServices.agyAdapterCommand
    var resolvedCount = 0
    hub.recoveryServices.agyAdapterCommand = {
      resolvedCount += 1
      if resolvedCount == 2 { currentCmd = cmdB }
      return baseResolve?()
    }

    XCTAssertTrue(hub.holdContinuationIfUnavailable(hub.rootSession))
    XCTAssertNotNil(hub.rootExhaustedStopBanner)
    XCTAssertEqual(hub.pendingAgyRetry?.source, .stopped)

    hub.submitHuman("!say 復帰後初回再試行")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(agyLog.texts, ["!say 復帰後初回再試行"])
  }
}
