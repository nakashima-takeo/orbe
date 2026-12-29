import Foundation
import OrbeTerminalWire
import XCTest

@testable import OrbeTerminalHost

final class UnappliedReportsTests: OrbeTestCase {
  func testAnAnswerForAReportDroppedToFitTheLimitDoesNotRemoveTheOnesStillWaiting() {
    let reports = (1...4).map { TerminalReport.hook(Data(repeating: $0, count: 400 * 1024)) }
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

  func testOnlyAnUndeliveredStatusTakesTheMessageOfTheSameStatusThatFollows() {
    var unapplied = UnappliedReports()
    unapplied.append(status(.working, "1", at: 1))
    unapplied.append(status(.working, "2", at: 2))
    XCTAssertEqual(unapplied.deliver(), [status(.working, "2", at: 1)], "時刻は最初のもの")

    unapplied.append(status(.working, "3", at: 3))
    unapplied.append(status(.blocked, "4", at: 4))
    unapplied.append(.hook(Data()))
    unapplied.append(status(.blocked, "5", at: 5))

    XCTAssertEqual(
      unapplied.deliver(),
      [
        status(.working, "3", at: 3), status(.blocked, "4", at: 4), .hook(Data()),
        status(.blocked, "5", at: 5),
      ])
  }

  func testStatusesInOneDeliveryFitInAFrame() throws {
    var unapplied = UnappliedReports()
    for index in 0..<20_000 {
      unapplied.append(status(index.isMultiple(of: 2) ? .working : .idle, nil, at: index))
    }

    let frame = try XCTUnwrap(HostMessage.reports(unapplied.deliver()).frames.first)

    XCTAssertGreaterThan(frame.payload.count, 1024 * 1024 / 2, "前提: 上限まで溜まる")
    XCTAssertLessThanOrEqual(frame.payload.count, Frame.payloadLimit)
  }

  private func status(
    _ state: ProgramStatus.State, _ message: String?, at seconds: Int
  ) -> TerminalReport {
    .programStatus(
      ProgramStatus(state: state, message: message),
      receivedAt: Date(timeIntervalSince1970: Double(seconds)))
  }
}
