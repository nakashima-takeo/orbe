import Foundation
import OrbeJobCore

/// Orbe が隠れていて使われていない間、macOS は Orbe の優先度を下げ、タイマーを遅らせる（App Nap）。遅れは十数秒になることがあるので、
/// ジョブを進めている間と、予定の時刻の前後だけ、これを止める。
///
/// 始めと終わりを対にして数えると、終わりを 1 つ数え忘れただけで、ずっと止めたままになる。止めるかどうかは、状態から毎回求める。
extension JobRunner {
  /// 予定の時刻の、どれだけ前から止めるか。止め始めるためのタイマーも遅れるので、その遅れより長くとる。
  private static let leadTime: TimeInterval = 120

  /// 返したものを解放すると終わる。Mac のスリープは妨げない。
  nonisolated static func preventAppNap() -> AnyObject {
    ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep, reason: "running jobs")
  }

  /// ステップの動きか、次の予定が変わったら呼ぶ。
  func syncActivity() {
    guard needsActivity else { return activity = nil }
    if activity == nil { activity = beginActivity() }
  }

  /// 次の予定のために、止め始める時刻。過ぎていれば nil。
  func activityStart(after time: Date) -> Date? {
    nextPlannedStart.map { $0 - Self.leadTime }.flatMap { $0 > time ? $0 : nil }
  }

  private var needsActivity: Bool {
    commands.values.contains(where: \.isWorking) || conversations.contains(where: \.isWorking)
      || creations.values.contains { !$0.isFinished } || isNearPlannedStart
  }

  private var isNearPlannedStart: Bool {
    guard phase == .ready, !isQuitting, let start = nextPlannedStart else { return false }
    let time = currentTime()
    return start - Self.leadTime <= time && time < start + MisfirePolicy.onTime
  }
}

extension RunningCommand {
  /// 再試行までの間でない。
  fileprivate var isWorking: Bool {
    if case .delaying = state { false } else { true }
  }
}
