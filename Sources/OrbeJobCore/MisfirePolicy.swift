import Foundation

/// 起動していない予定の回から、今起動する回を選ぶ規則。
public enum MisfirePolicy: Equatable, Sendable {
  /// 補完しない。定刻の回だけを起動する。
  case skip
  /// 最新の 1 回を起動する。
  case coalesceLatest
  /// 最新の 1 回を、遅れが `seconds` 秒以内のときだけ起動する。
  case within(seconds: Int)
  /// すべて起動する。
  case catchUpAll

  /// 前の実行が終わっていないとき、多重起動の指定によらず、見送りも中断もせずに順番を待つ。`parallel` なら、`limit` までは同時に動く。
  public var waitsForPreviousRun: Bool { self == .catchUpAll }

  /// 定刻の起動とみなす遅れの幅。タイマーは予定の時刻より必ずわずかに遅れて発火する。
  private static let onTime: TimeInterval = 60

  /// 今起動する回の起動日時。`due` の末尾部分になる。`due` には、まだ起動していない回の、`now` 以前の起動日時（時刻を変えた回は、
  /// 変えた後の日時）を昇順で渡す（検査しない）。
  /// 時刻を変えた回は、ほかの回とまとめずに 1 件ずつ渡す。ほかの回と同じ日時になることがあり、まとめると片方が起動しない。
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
