import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessACPConnectionTests {
  static let planQuotaJSON =
    #"{"pools":[{"poolId":"plan","state":"available","meters":["#
    + #"{"meterId":"five_hour","usedPercent":25,"window":"PT5H"}]}]}"#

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

  func testInitialClaudeRateLimitsKeepLatestValueInTypeOrderUntilCommit() throws {
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(), events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    _ = try HarnessTestSupport.awaitResult {
      try await conn.prompt(
        """
        !claude-rate-limit seven_day_opus 0.2 1900000000
        !claude-rate-limit five_hour 0.3 1900000000
        !claude-rate-limit seven_day_opus 0.9 1900000000
        """)
    }
    let signals = conn.initialQuotaSignals(for: .claude, committing: false)
    let limits = signals.compactMap { signal -> HarnessACPClaudeRateLimit? in
      guard case .claudeRateLimitReceived(let limit) = signal else { return nil }
      return limit
    }
    XCTAssertEqual(limits.map(\.rateLimitType), ["five_hour", "seven_day_opus"])
    XCTAssertEqual(limits.map(\.utilization), [0.3, 0.9])
    XCTAssertEqual(conn.initialQuotaSignals(for: .claude, committing: true), signals)
    XCTAssertTrue(conn.initialQuotaSignals(for: .claude, committing: false).isEmpty)
  }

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

  func testCancelledQuotaRequestKeepsConnectionUsable() throws {
    let quotaDumpPath = TestScratch.caseDir.appendingPathComponent("quota-requests.json").path
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: [
          "--quota-json", Self.planQuotaJSON, "--quota-hang",
          "--dump-quota-requests", quotaDumpPath,
        ]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    typealias Outcome = Result<HarnessACPQuotaStatus, Error>
    func startFetch(after gate: AsyncGate? = nil) -> (Task<Void, Never>, LockedBox<Outcome?>) {
      let outcome = LockedBox<Outcome?>(nil)
      let fetch = Task {
        if let gate { _ = await gate.wait(resumeOnCancel: true) }
        do {
          outcome.set(.success(try await conn.fetchQuotaStatus()))
        } catch {
          outcome.set(.failure(error))
        }
      }
      return (fetch, outcome)
    }

    let preGate = AsyncGate()
    let (preFetch, preOutcome) = startFetch(after: preGate)
    pumpMain(until: { preGate.hasEntered })
    preFetch.cancel()
    pumpMain(until: { preOutcome.get() != nil })
    assertCancelledQuotaOutcome(preOutcome.get())

    let preStop = try HarnessTestSupport.awaitResult { try await conn.prompt("!say 送信前取消後") }
    XCTAssertEqual(preStop, .endTurn)
    XCTAssertEqual(
      try Self.quotaRequestCount(atPath: quotaDumpPath), 0,
      "fetchQuotaStatus と prompt は同じ ioQueue と stdin を FIFO 順に通り、"
        + "handleQuotaStatus は runStdinLoop 上で受信件数を同期的に記録します。"
        + "経路や記録方法の変更時は、誤送信でこの検証が失敗することを再確認してください。")
    XCTAssertNil(conn.latestQuotaStatus)
    XCTAssertFalse(conn.hasExited)

    let (postFetch, postOutcome) = startFetch()
    pumpMain(until: { (try? Self.quotaRequestCount(atPath: quotaDumpPath)) == 1 })
    postFetch.cancel()
    pumpMain(until: { postOutcome.get() != nil })
    assertCancelledQuotaOutcome(postOutcome.get())

    let postStop = try HarnessTestSupport.awaitResult { try await conn.prompt("!say 継続") }
    XCTAssertEqual(postStop, .endTurn)
    XCTAssertFalse(conn.hasExited)
    XCTAssertNil(conn.latestQuotaStatus)
    XCTAssertEqual(try Self.quotaRequestCount(atPath: quotaDumpPath), 1)
  }

  private static func quotaRequestCount(atPath path: String) throws -> Int {
    guard FileManager.default.fileExists(atPath: path) else { return 0 }
    let json = try HarnessTestSupport.readJSON(atPath: path)
    return Int(try XCTUnwrap(json["count"]?.intValue))
  }

  private func assertCancelledQuotaOutcome(
    _ outcome: Result<HarnessACPQuotaStatus, Error>?,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard case .failure(let error)? = outcome else {
      return XCTFail(
        "quota/status の取消結果が不正です（\(String(describing: outcome))）", file: file, line: line)
    }
    XCTAssertTrue(
      error is CancellationError, "quota/status の取消時に想定外のエラー（\(error)）", file: file, line: line)
  }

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
