import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

private typealias Support = HarnessEngineTestSupport

/// ターン実行中の利用枠上限到達の検知。
///
/// 壊れると何が起きるか: `-32003` で止まった CLI が使える扱いのまま次の判定に選ばれ続ける。`agy` の警告を
/// 見逃して上限到達を反映できない、または裏取りなしに通常の完了を上限到達と誤判定する。裏取りの待機が中断で
/// 解けず、中断した会話が止まったままになる。
extension HarnessUsageEngineTests {
  private func lastOutcome(_ hub: HarnessHub) -> HarnessTurnOutcome? {
    hub.entries(forSession: "s1").compactMap { entry -> HarnessTurnOutcome? in
      if case .outcome(let outcome) = entry { return outcome }
      return nil
    }.last
  }

  private func startAgyHub(
    verifier: @escaping @MainActor (String?) async -> HarnessAgyExhaustionVerification
  ) throws -> HarnessHub {
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions(kind: .agy)) }
    hub.agyQuotaVerifier = verifier
    return hub
  }

  /// `-32003` で終わったターンは失敗として確定し、`error.data` の枠・リセット時刻を添えて使用量ストアへ即時に通知する。
  /// 他のエラーで終わったターンは上限到達として通知しない。
  func testQuotaExceededPromptErrorFailsTurnAndNotifiesUsageStore() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude))
    }
    defer { Support.shutdown(hub) }
    var signals: [HarnessUsageSignal] = []
    hub.onUsageSignal = { signals.append($0) }

    hub.submitHuman("!prompt-error -32000 {}")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman(
      #"!prompt-error -32003 {"poolId":"seven_day_opus","resetsAt":"2026-12-20T21:00:00Z"}"#)
    Support.waitForOutcomes(in: hub, atLeast: 2)

    guard case .failed = lastOutcome(hub) else {
      return XCTFail("上限到達のターンは失敗で終わる: \(String(describing: lastOutcome(hub)))")
    }
    guard signals.count == 1, case .quotaExceeded(.claude, _, let detail) = signals[0] else {
      return XCTFail("上限到達のターンだけが 1 回通知する: \(signals)")
    }
    XCTAssertEqual(detail.poolId, "seven_day_opus")
    XCTAssertEqual(detail.resetsAt, HarnessACPDecode.rfc3339Date("2026-12-20T21:00:00Z"))
    XCTAssertEqual(detail.source, .acpError)
  }

  /// `agy` の本文に改行直後の `⚠ ` が届き、裏取りで上限到達と確定したターンは上限到達の失敗で終わる。
  /// 警告がチャンクの境界で分かれて届いても検知する。
  func testAgyWarningVerifiedAsExhaustedFailsTurn() throws {
    var verifiedModels: [String?] = []
    let hub = try startAgyHub { model in
      verifiedModels.append(model)
      return .exhausted(poolId: "gemini", resetsAt: nil)
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      """
      !say-json "回答の途中です。\\n"
      !say ⚠
      !say  Quota exceeded.
      """)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(
      lastOutcome(hub), .failed(reason: HarnessMessages.agyQuotaExceededError, waits: []))
    XCTAssertEqual(verifiedModels.count, 1)
  }

  /// 警告を受けても裏取りで上限到達と確定しなければ通常どおり完了し、警告の無いターンでは裏取りしない。
  func testAgyTurnCompletesUnlessWarningIsVerified() throws {
    var verifyCount = 0
    let hub = try startAgyHub { _ in
      verifyCount += 1
      return .notExhausted
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say ⚠ Quota exceeded.")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .completed = lastOutcome(hub) else {
      return XCTFail("未超過なら完了する: \(String(describing: lastOutcome(hub)))")
    }
    hub.submitHuman("!say done")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    guard case .completed = lastOutcome(hub) else {
      return XCTFail("警告の無いターンは完了する: \(String(describing: lastOutcome(hub)))")
    }
    XCTAssertEqual(verifyCount, 1, "警告の無いターンでは裏取りしない")
  }

  /// 裏取りの待機中に中断すると、待機を取り消してターンを中断として確定する。
  func testInterruptDuringAgyVerificationCancelsTurnAndVerification() throws {
    let gate = AsyncGate()
    let hub = try startAgyHub { _ in
      await gate.wait() ? .exhausted(poolId: "gemini", resetsAt: nil) : .inconclusive
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman("!say ⚠ Quota exceeded.")
    pumpMain(until: { gate.hasEntered })
    _ = hub.interrupt()
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(lastOutcome(hub), .cancelled(cause: .interrupt))
    XCTAssertTrue(gate.wasCancelled, "裏取りの待機を取り消す")
  }
}
