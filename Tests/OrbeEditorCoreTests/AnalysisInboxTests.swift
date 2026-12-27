import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

@MainActor
final class AnalysisInboxTests: XCTestCase {
  func testResultsDepositedBeforeRegistrationWakeOnceOnTheNextMainTurn() {
    let inbox = AnalysisInbox()
    inbox.depositSyntax(version: 1)
    XCTAssertTrue(inbox.wait(until: .now()))

    var wakes = 0
    inbox.setWake {
      XCTAssertTrue(Thread.isMainThread)
      wakes += 1
    }
    XCTAssertEqual(wakes, 0)
    XCTAssertFalse(inbox.wait(until: .now()))

    nextTurn()
    XCTAssertEqual(wakes, 1)
    XCTAssertEqual(inbox.take().syntax.map(\.version), [1])
  }

  func testPendingWakeAfterSynchronousTakeRequiresNewResults() {
    for depositAgain in [false, true] {
      let inbox = AnalysisInbox()
      var wakes = 0
      inbox.depositSyntax(version: 1)
      inbox.setWake { wakes += 1 }
      XCTAssertEqual(inbox.take().syntax.map(\.version), [1])

      if depositAgain { inbox.depositSyntax(version: 2) }
      nextTurn()

      XCTAssertEqual(wakes, depositAgain ? 1 : 0)
      XCTAssertEqual(inbox.take().syntax.map(\.version), depositAgain ? [2] : [])

      if !depositAgain {
        inbox.depositSyntax(version: 3)
        nextTurn()
        XCTAssertEqual(wakes, 1)
        XCTAssertEqual(inbox.take().syntax.map(\.version), [3])
      }
    }
  }

  func testDeallocatedInboxDoesNotRunPendingWake() {
    for keepAlive in [false, true] {
      var wakes = 0
      var retained: AnalysisInbox?
      weak var weakInbox: AnalysisInbox?
      do {
        let inbox = AnalysisInbox()
        weakInbox = inbox
        if keepAlive { retained = inbox }
        inbox.depositSyntax(version: 1)
        inbox.setWake { wakes += 1 }
      }
      XCTAssertEqual(weakInbox == nil, !keepAlive)
      withExtendedLifetime(retained) { nextTurn() }
      XCTAssertEqual(wakes, keepAlive ? 1 : 0)
    }
  }

  func testPendingWakeUsesOnlyTheLatestReceiver() {
    let inbox = AnalysisInbox()
    inbox.setWake { XCTFail("差し替え前の通知先への通知") }
    inbox.depositSyntax(version: 1)

    var wakes = 0
    inbox.setWake { wakes += 1 }
    nextTurn()

    XCTAssertEqual(wakes, 1)
    XCTAssertEqual(inbox.take().syntax.map(\.version), [1])
  }

  func testUnreadResultsAllowAnotherWakeForTheNextDeposit() {
    let inbox = AnalysisInbox()
    var wakes = 0
    inbox.setWake { wakes += 1 }
    inbox.depositSyntax(version: 1)
    inbox.depositSyntax(version: 2)
    nextTurn()
    XCTAssertEqual(wakes, 1)

    inbox.depositSyntax(version: 3)
    nextTurn()

    XCTAssertEqual(wakes, 2)
    XCTAssertEqual(inbox.take().syntax.map(\.version), [1, 2, 3])
  }

  func testResultsDepositedDuringAWakeAreDeliveredOnTheNextTurn() {
    let inbox = AnalysisInbox()
    var deliveries: [[Int]] = []
    inbox.setWake { [weak inbox] in
      guard let inbox else { return }
      deliveries.append(inbox.take().syntax.map(\.version))
      if deliveries.count == 1 {
        inbox.depositSyntax(version: 2)
        XCTAssertEqual(deliveries, [[1]])
      }
    }

    inbox.depositSyntax(version: 1)
    nextTurn()
    nextTurn()

    XCTAssertEqual(deliveries, [[1], [2]])
    XCTAssertTrue(inbox.take().syntax.isEmpty)
  }

  func testConcurrentRegistrationAndDepositWakeOncePerInbox() {
    let inboxes = (0..<100).map { _ in AnalysisInbox() }
    let deposits = DispatchGroup()
    var wakes = Array(repeating: 0, count: inboxes.count)

    for (version, inbox) in inboxes.enumerated() {
      DispatchQueue.global().async(group: deposits) { inbox.depositSyntax(version: version) }
    }
    for (version, inbox) in inboxes.enumerated() {
      inbox.setWake { wakes[version] += 1 }
    }
    XCTAssertEqual(deposits.wait(timeout: .now() + 5), .success)
    nextTurn()

    for (version, inbox) in inboxes.enumerated() {
      XCTAssertEqual(wakes[version], 1, "版 \(version)")
      XCTAssertEqual(inbox.take().syntax.map(\.version), [version])
    }
  }
}

extension AnalysisInbox {
  fileprivate func depositSyntax(version: Int) {
    let outcome = SyntaxOutcome(
      generation: 0, version: version, roles: RoleRuns(length: 1), changed: [0],
      visibleRequest: 0, visibleReady: true, complete: true)
    deposit { $0.syntax.append(outcome) }
  }
}
