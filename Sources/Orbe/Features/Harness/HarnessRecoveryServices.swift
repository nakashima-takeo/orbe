import Foundation

/// 回復待ちの再確認に使う外部の口。本番は会話レジストリが利用枠ストアと workspace の設定で結線する。
struct HarnessRecoveryServices {
  var timing: HarnessRecoveryTiming
  var scheduleTimer: HarnessRecoveryTimerScheduler
  /// 指定 CLI の利用枠を取り直し、稼働中の接続から今回取得できた CLI を返す。
  var refreshUsage: @MainActor ([HarnessAgentKind]) async -> Set<HarnessAgentKind>
  /// 指定 CLI の利用枠を稼働中の接続から取得済みか（未接続の `claude` の裏取りを省けるか）。
  var hasLiveQuotaConnection: @MainActor (HarnessAgentKind) -> Bool

  /// 会話レジストリへ結線される前の既定（利用枠の取り直しなし）。
  static var standalone: Self {
    Self(
      timing: .default,
      scheduleTimer: wallClockTimer,
      refreshUsage: { _ in [] },
      hasLiveQuotaConnection: { _ in false })
  }

  /// 壁時計の 1 ショットタイマー（スリープを挟んでも解除時刻の基準をずらさない）。
  static let wallClockTimer: HarnessRecoveryTimerScheduler = { fireAt, onFire in
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(wallDeadline: .now() + max(0, fireAt.timeIntervalSinceNow))
    timer.setEventHandler {
      MainActor.assumeIsolated { onFire() }
    }
    timer.resume()
    return { timer.cancel() }
  }
}
