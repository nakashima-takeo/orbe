import OrbeTestSupport
import XCTest

@testable import Orbe

extension RelayInstallerTests {
  private var refused: CloudflareRejection { .init(status: 500, code: "10013", message: "busy") }

  private func waitForPause(
    _ seconds: TimeInterval, file: StaticString = #filePath, line: UInt = #line
  ) {
    clock.passPause(seconds, file: file, line: line)
  }

  func testARefusedAuthorizationEndsWithoutARequest() throws {
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    _ = try ReturnVisit.open(returnAddress(["error": "access_denied"]))
    waitForResult()
    XCTAssertEqual(installer.state, .failed(.install, .authorizationDenied))
    XCTAssertEqual(cloudflare.calls, [])
    XCTAssertEqual(broughtToFront, 1)
  }

  func testAnotherErrorShowsOnlyItsName() throws {
    for (sent, shown) in [("server_error", "server_error"), ("<b>secret</b>", "unknown_error")] {
      installer.start(.install, for: RelayStoreFake(), language: .ja)
      _ = try ReturnVisit.open(returnAddress(["error": sent, "error_description": "secret"]))
      waitForResult()
      guard case .failed(.install, .rejected(let rejection), nil) = installer.state else {
        return XCTFail("\(installer.state)")
      }
      XCTAssertEqual(rejection.text, shown)
    }
  }

  func testAFailedExchangeDoesNotShowWhatWasSent() throws {
    cloudflare.faults[.token] = [
      .replied(400, #"{"error": "invalid_grant", "error_description": "secret-code"}"#)
    ]
    let state = try finish(.install, for: RelayStoreFake())
    XCTAssertEqual(
      state, .failed(.install, .rejected(.init(status: 400, code: "invalid_grant"))))
    XCTAssertFalse("\(state)".contains("secret"))
    XCTAssertEqual(cloudflare.calls, [.token])
    nextTurn()
    XCTAssertFalse(installer.needsManualRevocation)
  }

  func testAnAuthorizationThatMayHaveBeenGrantedIsReportedUntilItExpires() throws {
    let faults: [CloudflareFake.Fault] = [.lost, .replied(502, ""), .replied(200, "{}"), .held]
    for fault in faults {
      cloudflare.faults[.token] = [fault]
      try authorize(.install, for: RelayStoreFake())
      if case .held = fault {
        pumpMain(until: { cloudflare.held == 1 })
        clock.advance(by: 120)
      }
      pumpMain(until: { installer.needsManualRevocation }, "\(fault)")
      XCTAssertTrue(installer.state.isResult)
      clock.advance(by: 3_600)
      XCTAssertFalse(installer.needsManualRevocation)
    }
    XCTAssertEqual(Set(cloudflare.calls), [.token])
  }

  func testOnlyASingleAccountIsAccepted() throws {
    let account = cloudflare.accounts[0]
    let cases: [([RelayInstallation.Account], RelayFailure)] = [
      ([], .noAccount), ([account, .init(id: "account-2", name: "Other")], .severalAccounts),
    ]
    for (index, (accounts, failure)) in cases.enumerated() {
      cloudflare.accounts = accounts
      XCTAssertEqual(
        try finish(.install, for: RelayStoreFake()), .failed(.install, failure))
      waitForCalls(.revoke, index + 1)
    }
    XCTAssertEqual(Set(cloudflare.calls), [.token, .accounts, .revoke])
  }

  func testAFailureBeforePlacingPlacesNothingAndRevokesTheAuthorization() throws {
    let steps: [CloudflareFake.Call] = [.accounts, .readSubdomain, .createSubdomain]
    cloudflare.subdomain = nil
    for (index, step) in steps.enumerated() {
      let store = RelayStoreFake()
      let sentCount = cloudflare.calls.count
      cloudflare.faults[step] = [.refused(500, code: 10_013, message: "busy")]
      XCTAssertEqual(
        try finish(.install, for: store), .failed(.install, .rejected(refused)), "\(step)")
      waitForCalls(.revoke, index + 1)
      XCTAssertEqual(
        Array(cloudflare.calls.dropFirst(sentCount)), [.token] + steps[...index] + [.revoke])
      XCTAssertNil(store.relay, "\(step)")
    }
  }

  func testAFailureAfterPlacingRemovesTheWorker() throws {
    cloudflare.faults[.expose] = [.refused(403, code: 10_000, message: "no")]
    let store = RelayStoreFake()
    XCTAssertEqual(
      try finish(.install, for: store),
      .failed(.install, .rejected(.init(status: 403, code: "10000", message: "no"))))
    waitForCalls(.revoke)
    XCTAssertEqual(cloudflare.workers, [])
    XCTAssertEqual(cloudflare.calls.suffix(4), [.put, .expose, .delete, .revoke])
    XCTAssertNil(store.relay)
  }

  func testOnlyTheAddressIsTurnedOnAgainWhenCloudflareFails() throws {
    let busy = CloudflareFake.Fault.refused(500, code: 10_013, message: "busy")
    for count in [2, 3] {
      cloudflare.requests = []
      cloudflare.faults[.expose] = Array(repeating: busy, count: count)
      let store = RelayStoreFake()
      try authorize(.install, for: store)
      for gap in [1.0, 3] { waitForPause(gap) }
      waitForResult()
      waitForCalls(.revoke)
      let exposures = Array(repeating: CloudflareFake.Call.expose, count: 3)
      let isPlaced = count == 2
      XCTAssertEqual(installer.state.isDone, isPlaced, "\(installer.state)")
      XCTAssertEqual(store.relay != nil, isPlaced)
      XCTAssertEqual(
        Array(cloudflare.calls.drop { $0 != .put }),
        [.put] + exposures + (isPlaced ? [] : [.delete]) + [.revoke])
    }
    XCTAssertEqual(installer.state, .failed(.install, .rejected(refused)))
  }

  func testAnAnswerThatCannotBeReadIsNotShownAsAnHTTPFailure() throws {
    cloudflare.faults[.accounts] = [.replied(200, #"{"success": true, "result": "secret"}"#)]
    guard
      case .failed(.install, .rejected(let rejection), nil) =
        try finish(.install, for: RelayStoreFake())
    else { return XCTFail("\(installer.state)") }
    XCTAssertEqual(rejection.text, "unexpected_response")
  }

  func testAFailureToSaveRemovesTheWorker() throws {
    let store = RelayStoreFake()
    store.fault = CocoaError(.fileWriteOutOfSpace)
    XCTAssertEqual(
      try finish(.install, for: store),
      .failed(.install, .notSaved(CocoaError(.fileWriteOutOfSpace).localizedDescription)))
    XCTAssertEqual(cloudflare.workers, [])
  }

  func testAWorkerPlacedAfterTheFirstCheckIsRemoved() throws {
    cloudflare.faults[.put] = [.lost]
    try authorize(.install, for: RelayStoreFake())
    waitForCalls(.delete)
    let name = try XCTUnwrap(cloudflare.sent(.delete).first?.path.split(separator: "/").last)
    cloudflare.workers = [String(name)]
    waitForPause(3)
    waitForResult()
    XCTAssertEqual(installer.state, .failed(.install, .unreachable))
    XCTAssertEqual(cloudflare.workers, [])
  }

  func testARefusedPlacementIsNotRemoved() throws {
    cloudflare.faults[.put] = [.refused(403, code: 10_000, message: #"no\u202E\n"#)]
    XCTAssertEqual(
      try finish(.install, for: RelayStoreFake()),
      .failed(.install, .rejected(.init(status: 403, code: "10000", message: "no"))))
    waitForCalls(.revoke)
    XCTAssertEqual(cloudflare.sent(.delete).count, 0)
  }

  func testAWorkerThatCannotBeRemovedIsNamed() throws {
    cloudflare.faults[.expose] = [.refused(403)]
    cloudflare.faults[.delete] = [.refused(500), .refused(500), .refused(500)]
    try authorize(.install, for: RelayStoreFake())
    waitForPause(3)
    waitForPause(10)
    waitForResult()
    XCTAssertEqual(
      installer.state,
      .failed(
        .install, .rejected(.init(status: 403)), leftover: try XCTUnwrap(cloudflare.workers.first)))
    waitForCalls(.revoke)
  }

  func testRemovingStopsAfterThirtySecondsSoThatTheAuthorizationIsRevoked() throws {
    cloudflare.faults[.expose] = [.refused(403)]
    cloudflare.faults[.delete] = [.held]
    try authorize(.install, for: RelayStoreFake())
    pumpMain(until: { cloudflare.held == 1 })
    XCTAssertEqual(cloudflare.sent(.revoke).count, 0)
    waitForPause(30)
    waitForCalls(.revoke)
    XCTAssertEqual(cloudflare.sent(.delete).count, 1)
  }

  func testTheWorkStopsAfterTwoMinutes() throws {
    cloudflare.faults[.accounts] = [.held]
    try authorize(.install, for: RelayStoreFake())
    pumpMain(until: { cloudflare.held == 1 })
    XCTAssertEqual(installer.state, .running(.install, .working))
    waitForPause(120)
    waitForResult()
    XCTAssertEqual(installer.state, .failed(.install, .unreachable))
    waitForCalls(.revoke)
  }

  func testAnAuthorizationThatCannotBeRevokedIsReportedUntilItExpires() throws {
    cloudflare.faults[.revoke] = [.refused(500), .lost, .refused(500), .refused(500)]
    let store = RelayStoreFake()
    XCTAssertEqual(
      try finish(.install, for: store),
      .done(.placed(.init(kind: .new, isSubdomainNew: false, route: nil))),
      "取り消しを待たずに結果を出す")
    for gap in [3.0, 10, 30] { waitForPause(gap) }
    pumpMain(until: { installer.needsManualRevocation })
    XCTAssertEqual(cloudflare.sent(.revoke).count, 4)
    clock.advance(by: 3_600)
    XCTAssertFalse(installer.needsManualRevocation)
  }

  private func quit() throws -> () -> Bool {
    var hasEnded = false
    let shutdown = try XCTUnwrap(installer.beginShutdown())
    Task {
      await shutdown.value
      hasEnded = true
    }
    return { hasEnded }
  }

  func testQuittingRemovesWhatWasPlacedAndRevokesTheAuthorization() throws {
    cloudflare.faults[.expose] = [.held]
    try authorize(.install, for: RelayStoreFake())
    pumpMain(until: { cloudflare.held == 1 })
    let hasEnded = try quit()
    pumpMain(until: { hasEnded() })
    XCTAssertEqual(cloudflare.workers, [])
    XCTAssertEqual(cloudflare.calls.suffix(2), [.delete, .revoke])
    XCTAssertNil(installer.beginShutdown())
  }

  func testQuittingRevokesTheAuthorizationWithoutWaitingLongForTheRemoval() throws {
    // 置いている途中・消す要求の応答待ち・やり直しまでの待ちの、どこで終了しても同じ。
    let cases: [(expose: CloudflareFake.Fault, deletes: [CloudflareFake.Fault])] = [
      (.held, [.held]), (.refused(403), [.held]), (.refused(403), [.refused(500), .held]),
    ]
    for (index, (expose, deletes)) in cases.enumerated() {
      cloudflare.faults = [.expose: [expose], .delete: deletes]
      let removals = cloudflare.sent(.delete).count
      try authorize(.install, for: RelayStoreFake())
      if deletes.count > 1 {
        pumpMain(until: { clock.scheduled.contains { $0.deadline == clock.timerNow + 3 } })
      } else {
        pumpMain(until: { cloudflare.held == 1 })
      }
      let hasEnded = try quit()
      waitForCalls(.delete, removals + deletes.count)
      clock.advance(by: 0.9)
      nextTurn()
      XCTAssertEqual(cloudflare.sent(.revoke).count, index, "\(index)")
      clock.advance(by: 0.1)
      pumpMain(until: { hasEnded() }, "\(index)")
      XCTAssertEqual(cloudflare.sent(.revoke).count, index + 1, "\(index)")
    }
  }

  func testQuittingWaitsForThreeSecondsAtMost() throws {
    cloudflare.faults[.revoke] = [.held]
    _ = try finish(.install, for: RelayStoreFake())
    pumpMain(until: { cloudflare.held == 1 })
    let hasEnded = try quit()
    XCTAssertFalse(hasEnded())
    waitForPause(3)
    pumpMain(until: { hasEnded() })
    clock.advance(by: 3_600)
    pumpMain(until: { cloudflare.held == 0 })
  }
}
