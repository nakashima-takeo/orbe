import Foundation

struct HarnessRecoveryServices {
  var performBatchedPolicyUpdates: @MainActor (@MainActor () -> Void) -> Void = { $0() }
  var timing: HarnessRecoveryTiming
  var scheduleTimer: HarnessRecoveryTimerScheduler
  var refreshUsage: @MainActor ([HarnessAgentKind]) async -> Set<HarnessAgentKind>
  var hasLiveQuotaConnection: @MainActor (HarnessAgentKind) -> Bool

  static var standalone: Self {
    Self(
      timing: .default,
      scheduleTimer: wallClockTimer,
      refreshUsage: { _ in [] },
      hasLiveQuotaConnection: { _ in false })
  }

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
