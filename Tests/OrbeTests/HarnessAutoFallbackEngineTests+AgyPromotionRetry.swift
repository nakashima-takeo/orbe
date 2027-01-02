import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testHubManualRetrySucceedsAfterInferredPoolIdPromotesToOfficialId() throws {
    let log = HarnessPromptLog()
    let command = unprobeable(log, extra: ["--add-model", "gemini-pro"])
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: workspace, kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)

    hub.submitHuman("!prompt-error -32003 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(runtime.usageStore.agyQuota(for: adapter)?.pools.map(\.id), ["gemini"])

    let promotionRaw =
      #"{"pools":[{"poolId":"gemini-pro","state":"available","meters":["#
      + #"{"meterId":"secondary","usedPercent":20,"window":"P7D"}]}]}"#
    let promotion = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(
        try XCTUnwrap(HarnessJSONValue.parse(line: Data(promotionRaw.utf8)))))
    runtime.usageStore.handleSignal(
      .quotaStatusUpdated(kind: .agy, status: promotion, agyAdapterCommand: adapter))
    XCTAssertEqual(runtime.usageStore.agyQuota(for: adapter)?.pools.map(\.id), ["gemini-pro"])

    hub.submitHuman("!say 昇格後の手動再試行")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(log.texts.last, "!say 昇格後の手動再試行")
    let after = try XCTUnwrap(runtime.usageStore.agyQuota(for: adapter))
    XCTAssertEqual(after.pools.map(\.id), ["gemini-pro"])
    XCTAssertNil(after.pools.first?.fiveHour)
    XCTAssertEqual(after.pools.first?.weekly?.usedPercent, 20)
  }
}
