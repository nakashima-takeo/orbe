import Foundation

/// 全候補不可で止まったドラフトの最短回復時刻に、起動時解決の再評価を 1 回だけ予約する。時刻の経過だけでは
/// 判定材料の変更通知が出ないため、回復した時点でバナーを外すにはこの予約が要る。
@MainActor
final class HarnessFallbackRecoveryScheduler {
  /// 回復時刻の到来から再評価までの余裕（解除時刻ちょうどの境界で到達のまま評価しないため）。
  static let margin: TimeInterval = 2

  /// 待機の実体（テストでは時刻の経過を差し替える）。
  var sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
    try await Task.sleep(for: .seconds(seconds))
  }
  private(set) var scheduledAt: Date?
  private var task: Task<Void, Never>?

  /// `earliest` が予約中と同じなら何もしない。変われば既存の予約を取り消して張り直す（`nil` は取り消すだけ）。
  func schedule(at earliest: Date?, now: Date, fire: @escaping @MainActor () -> Void) {
    guard earliest != scheduledAt else { return }
    task?.cancel()
    task = nil
    scheduledAt = earliest
    guard let earliest else { return }
    let delay = max(earliest.timeIntervalSince(now), 0) + Self.margin
    let sleep = self.sleep
    task = Task { [weak self] in
      do { try await sleep(delay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      self.scheduledAt = nil
      self.task = nil
      fire()
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    scheduledAt = nil
  }
}
