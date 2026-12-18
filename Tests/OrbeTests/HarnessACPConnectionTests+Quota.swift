import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `agentCapabilities.quota` の検出・`quota/status` 取得・`quota/status_update` 受信と、取消可能な要求が
/// 接続を壊さないことを守る。
///
/// 壊れると何が起きるか: 使用量を出せる CLI で使用量が出ない、または出せない CLI へ要求して失敗し続ける。
/// 応答しない `quota/status` の時間切れで接続ごと失われ、会話が続けられなくなる。
extension HarnessACPConnectionTests {
  static let planQuotaJSON =
    #"{"pools":[{"poolId":"plan","state":"available","meters":["#
    + #"{"meterId":"five_hour","usedPercent":25,"window":"PT5H"}]}]}"#

  /// `--quota-json` を広告した接続だけが `supportsQuota` となり、`quota/status` を復号して最新値として保持する。
  func testQuotaCapabilityAndStatusFetch() throws {
    let plain = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(), events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(plain) }
    XCTAssertFalse(plain.info.supportsQuota)

    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: ["--quota-json", Self.planQuotaJSON]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    XCTAssertTrue(conn.info.supportsQuota)
    XCTAssertNil(conn.latestQuotaStatus)

    let status = try HarnessTestSupport.awaitResult { try await conn.fetchQuotaStatus() }
    XCTAssertEqual(status.pools.map(\.poolId), ["plan"])
    XCTAssertEqual(status.pools.first?.meters.first?.usedPercent, 25)
    XCTAssertEqual(status.pools.first?.state, .available)
    pumpMain(until: { conn.latestQuotaStatus == status })
  }

  /// `quota/status_update` 通知は通知口へ届き、最新値として保持される。
  func testQuotaStatusUpdateNotificationIsDeliveredAndRetained() throws {
    let received = LockedBox<[HarnessACPQuotaStatus]>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: ["--quota-json", Self.planQuotaJSON]),
        events: HarnessTestSupport.makeEvents(onQuotaStatusUpdate: { status in
          received.mutate { $0.append(status) }
        }))
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    let push =
      #"{"pools":[{"poolId":"plan","state":"exhausted","meters":["#
      + #"{"meterId":"seven_day","usedPercent":100,"window":"P7D","status":"exceeded"}]}]}"#
    _ = try HarnessTestSupport.awaitResult { try await conn.prompt("!quota-push \(push)") }
    pumpMain(until: { received.get().count == 1 })
    let status = try XCTUnwrap(received.get().first)
    XCTAssertEqual(status.pools.first?.state, .exhausted)
    XCTAssertEqual(status.pools.first?.meters.first?.status, .exceeded)
    XCTAssertEqual(conn.latestQuotaStatus, status)
  }

  /// 応答しない `quota/status` を取り消すと `CancellationError` で戻り、接続は維持されて会話を続けられる。
  /// 送信前の取消・送信後の取消のどちらでも同じ。
  func testCancelledQuotaRequestKeepsConnectionUsable() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: [
          "--quota-json", Self.planQuotaJSON, "--quota-hang",
        ]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    for delay in [0.0, 0.2] {
      let outcome = LockedBox<Result<HarnessACPQuotaStatus, Error>?>(nil)
      let fetch = Task {
        do {
          outcome.set(.success(try await conn.fetchQuotaStatus()))
        } catch {
          outcome.set(.failure(error))
        }
      }
      if delay > 0 { Thread.sleep(forTimeInterval: delay) }
      fetch.cancel()
      pumpMain(until: { outcome.get() != nil })
      guard case .failure(let error)? = outcome.get() else {
        return XCTFail("取消した quota/status が成功扱いになった")
      }
      XCTAssertTrue(error is CancellationError, "取消は CancellationError で戻る: \(error)")
    }

    XCTAssertFalse(conn.hasExited)
    let stop = try HarnessTestSupport.awaitResult { try await conn.prompt("!say 継続") }
    XCTAssertEqual(stop, .endTurn)
  }

  /// 取り消した `quota/status` の応答が後から届いても破棄され、後続の要求の応答として扱われない。
  func testLateResponseToCancelledQuotaRequestDoesNotAnswerLaterRequest() throws {
    let received = LockedBox(0)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: [
          "--quota-json", Self.planQuotaJSON, "--quota-defer",
        ]),
        events: HarnessTestSupport.makeEvents(onQuotaStatusUpdate: { _ in
          received.mutate { $0 += 1 }
        }))
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    let outcome = LockedBox<Error?>(nil)
    let fetch = Task {
      do {
        _ = try await conn.fetchQuotaStatus()
      } catch {
        outcome.set(error)
      }
    }
    pumpMain(until: { received.get() == 1 })
    fetch.cancel()
    pumpMain(until: { outcome.get() != nil })
    XCTAssertTrue(outcome.get() is CancellationError)

    let stop = try HarnessTestSupport.awaitResult {
      try await conn.prompt("!quota-release\n!say 継続")
    }
    XCTAssertEqual(stop, .endTurn)
  }
}
