import Foundation

struct PrResultsSchedule {
  static let busyInterval: TimeInterval = 15
  static let idleInterval: TimeInterval = 60

  var isWatched = false
  var isAppActive: Bool
  private(set) var isReading = false
  private(set) var lastAnswered: Date?
  private(set) var hasRunningChecks = false

  init(isAppActive: Bool) {
    self.isAppActive = isAppActive
  }

  func delay(at now: Date) -> TimeInterval? {
    guard isWatched, isAppActive, !isReading else { return nil }
    guard let lastAnswered else { return 0 }
    let interval = hasRunningChecks ? Self.busyInterval : Self.idleInterval
    return max(0, lastAnswered.addingTimeInterval(interval).timeIntervalSince(now))
  }

  mutating func readDidStart() {
    isReading = true
  }

  mutating func readDidFinish(
    _ result: Result<GitHubPullRequestResults, GitHubFailure>, at now: Date
  ) {
    isReading = false
    lastAnswered = now
    hasRunningChecks = ((try? result.get())?.checkCounts[.running] ?? 0) > 0
  }
}
