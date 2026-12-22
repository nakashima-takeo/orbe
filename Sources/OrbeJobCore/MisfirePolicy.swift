import Foundation

/// 起動していない予定日時から、今起動する回を選ぶ規則。
public enum MisfirePolicy: Equatable, Sendable {
  /// 補完しない。定刻の回だけを起動する。
  case skip
  /// 最新の 1 回を起動する。
  case coalesceLatest
  /// 最新の 1 回を、遅れが `seconds` 秒以内のときだけ起動する。
  case within(seconds: Int)
  /// すべて起動する。
  case catchUpAll

  /// 定刻の起動とみなす遅れの幅。タイマーは予定の時刻より必ずわずかに遅れて発火する。
  private static let onTime: TimeInterval = 60

  /// 今起動する回（昇順）。`due` には、まだ起動していない `now` 以前の予定日時を昇順で渡す（検査しない）。
  public func starts(due: [Date], now: Date) -> [Date] {
    guard let latest = due.last else { return [] }
    let delay = now.timeIntervalSince(latest)
    let onTime = delay < Self.onTime
    switch self {
    case .skip: return onTime ? [latest] : []
    case .coalesceLatest: return [latest]
    case .within(let seconds): return onTime || delay <= TimeInterval(seconds) ? [latest] : []
    case .catchUpAll: return due
    }
  }
}
