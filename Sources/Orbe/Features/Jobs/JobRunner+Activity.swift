import Foundation
import OrbeJobCore

extension JobRunner {
  private static let leadTime: TimeInterval = 120

  nonisolated static func preventAppNap() -> AnyObject {
    ProcessInfo.processInfo.beginActivity(
      options: .userInitiatedAllowingIdleSystemSleep, reason: "running jobs")
  }

  func syncActivity() {
    guard needsActivity else { return activity = nil }
    if activity == nil { activity = beginActivity() }
  }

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
  fileprivate var isWorking: Bool {
    if case .delaying = state { false } else { true }
  }
}
