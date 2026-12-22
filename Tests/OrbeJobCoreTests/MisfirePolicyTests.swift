import OrbeJobCore
import XCTest

/// 補完——起動していない予定日時から、今起動する回を選ぶ。
///
/// 壊れると何が起きるか。定刻のジョブが起動しない。スリープからの復帰直後に、同じジョブが何十回も続けて起動する。
/// 補完するはずの回が失われる。
final class MisfirePolicyTests: XCTestCase {
  /// 5 分間隔のジョブの、3 時間分の回。
  private let due = (0..<36).map {
    Fixture.date("2026-06-19 09:00").addingTimeInterval(Double($0) * 300)
  }
  private var latest: Date { due[due.count - 1] }

  private func starts(_ policy: MisfirePolicy, secondsLate: TimeInterval) -> [Date] {
    policy.starts(due: due, now: latest.addingTimeInterval(secondsLate))
  }

  /// 1 分未満の遅れは定刻とみなし、どの種類でも最新の回を起動する。
  func testAnOccurrenceLessThanAMinuteLateIsOnTime() {
    for policy in [MisfirePolicy.skip, .coalesceLatest, .within(seconds: 30)] {
      XCTAssertEqual(starts(policy, secondsLate: 59), [latest], "\(policy)")
    }
    XCTAssertEqual(starts(.skip, secondsLate: 60), [])
    XCTAssertEqual(starts(.within(seconds: 30), secondsLate: 60), [])
  }

  func testMissedOccurrencesAreMadeUpAsThePolicySays() {
    XCTAssertEqual(starts(.coalesceLatest, secondsLate: 86_400), [latest])
    XCTAssertEqual(starts(.catchUpAll, secondsLate: 86_400), due)
    XCTAssertEqual(starts(.within(seconds: 3600), secondsLate: 3600), [latest])
    XCTAssertEqual(starts(.within(seconds: 3600), secondsLate: 3601), [])
  }
}
