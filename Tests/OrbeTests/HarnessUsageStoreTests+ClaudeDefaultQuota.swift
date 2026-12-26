import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageStoreTests {
  private func claudeQuotaStatus(_ text: String) throws -> HarnessACPQuotaStatus {
    let value = try XCTUnwrap(HarnessJSONValue.parse(line: Data(text.utf8)))
    return try XCTUnwrap(HarnessACPDecode.quotaStatus(value))
  }

  func testClaudeDefaultOverageRejectionPrefersSessionHintsAndFallsBackToProvider() throws {
    let store = makeStore(StubHarnessUsageProvider())
    store.modelHintsProvider = { HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6") }
    let fullStatus = try claudeQuotaStatus(
      #"{"pools":["#
        + #"{"poolId":"plan","state":"available","meters":["#
        + #"{"meterId":"five_hour","usedPercent":40,"window":"PT5H"}]},"#
        + #"{"poolId":"seven_day_opus","state":"exhausted","meters":["#
        + #"{"meterId":"seven_day_opus","usedPercent":100,"window":"P7D"}]},"#
        + #"{"poolId":"seven_day_sonnet","state":"available","meters":["#
        + #"{"meterId":"seven_day_sonnet","usedPercent":20,"window":"P7D"}]}]}"#)
    let detail = HarnessTurnQuotaExceeded(
      poolId: nil, meterId: nil, resetsAt: nil,
      rateLimit: HarnessACPClaudeRateLimit(
        rateLimitType: "overage", status: .exceeded, utilization: 1, resetsAt: nil),
      source: .acpError)

    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: fullStatus))
    store.handleSignal(
      .quotaExceeded(
        kind: .claude, model: "default",
        sessionModelHints: HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"),
        detail: detail))
    let opusQuota = store.quota(for: .claude)
    XCTAssertEqual(
      opusQuota.overage?.runtimeRejection?.scopedPoolIds, ["plan", "seven_day_opus"],
      "sessionModelHints を modelHintsProvider より優先する")
    XCTAssertTrue(
      opusQuota.isRuntimeOverageRejectionActive(
        forModel: "default",
        hints: HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6"), at: wallClock))
    XCTAssertFalse(
      opusQuota.isRuntimeOverageRejectionActive(
        forModel: "claude-sonnet-4-6", hints: .empty, at: wallClock))

    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: fullStatus))
    store.handleSignal(
      .quotaExceeded(kind: .claude, model: "default", sessionModelHints: .empty, detail: detail))
    XCTAssertEqual(
      store.quota(for: .claude).overage?.runtimeRejection?.scopedPoolIds, ["plan"],
      "非 nil の .empty セッションヒントは provider へフォールバックしない")

    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: fullStatus))
    store.handleSignal(
      .quotaExceeded(kind: .claude, model: "default", sessionModelHints: nil, detail: detail))
    XCTAssertEqual(
      store.quota(for: .claude).overage?.runtimeRejection?.scopedPoolIds,
      ["plan", "seven_day_sonnet"],
      "sessionModelHints が nil のときだけ modelHintsProvider へフォールバックする")
  }
}
