import Foundation
import XCTest

@testable import OrbeTerminalHost

final class UnappliedReportsTests: OrbeTestCase {
  func testAnAnswerForAReportDroppedToFitTheLimitDoesNotRemoveTheOnesStillWaiting() {
    let reports = (1...4).map { Data(repeating: $0, count: 400 * 1024) }
    var unapplied = UnappliedReports()
    for report in reports {
      unapplied.append(report)
      XCTAssertEqual(unapplied.deliver(), [report], "まだ渡していない分だけを渡す")
    }

    XCTAssertEqual(unapplied.all, Array(reports[2...]), "1MiB を超えた分は、渡した後でも古いものから捨てる")
    for remaining in [reports[2...], reports[2...], reports[3...], []] {
      unapplied.removeOldestDelivery()
      XCTAssertEqual(unapplied.all, Array(remaining))
    }
  }
}
