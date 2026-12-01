import Foundation

/// 結果の係の定期の判断（時刻を引数で受ける）。見ている者がいて、Orbe が前面で、かつ読んでいない間は、最後に答えが届いて
/// から、その答えに実行中か待ちのチェックが在れば `busyInterval`、ほかは `idleInterval` の後に読む。
struct PrResultsSchedule {
  /// 実行中か待ちのチェックが在るときの間。
  static let busyInterval: TimeInterval = 15
  /// ほか（チェックが終わっている・無い・読みが失敗した）の間。
  static let idleInterval: TimeInterval = 60

  /// 見ている者がいるか。
  var isWatched = false
  /// Orbe が前面か。
  var isAppActive: Bool
  /// 読んでいる。
  private(set) var isReading = false
  /// 最後に答え（読めた・失敗した）が届いた時刻。まだ無ければ、読めるようになったらすぐ読む。
  private(set) var lastAnswered: Date?
  /// 最後の答えが読めた結果で、実行中か待ちのチェックが在る。
  private(set) var hasRunningChecks = false

  init(isAppActive: Bool) {
    self.isAppActive = isAppActive
  }

  /// 次に読むまでの間（nil なら読まない）。過ぎていれば 0。
  func delay(at now: Date) -> TimeInterval? {
    guard isWatched, isAppActive, !isReading else { return nil }
    guard let lastAnswered else { return 0 }
    let interval = hasRunningChecks ? Self.busyInterval : Self.idleInterval
    return max(0, lastAnswered.addingTimeInterval(interval).timeIntervalSince(now))
  }

  mutating func readDidStart() {
    isReading = true
  }

  /// 答え `result` が時刻 `now` に届いた。
  mutating func readDidFinish(
    _ result: Result<GitHubPullRequestResults, GitHubFailure>, at now: Date
  ) {
    isReading = false
    lastAnswered = now
    hasRunningChecks = ((try? result.get())?.checkCounts[.running] ?? 0) > 0
  }
}
