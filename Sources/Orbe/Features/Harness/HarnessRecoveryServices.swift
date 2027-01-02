import Foundation

struct HarnessRecoveryServices {
  var performBatchedPolicyUpdates: @MainActor (@MainActor () -> Void) -> Void = { $0() }
  var timing: HarnessRecoveryTiming
  var scheduleTimer: HarnessRecoveryTimerScheduler
  var refreshUsage: @MainActor ([HarnessAgentKind]) async -> Void
  var connectedAgyQuota:
    (@MainActor (HarnessAdapterCommand, HarnessVerifiedAgyQuota?, String?) -> HarnessCLIQuota?)?
  var agyQueryProgress:
    @MainActor (HarnessAdapterCommand, String?) -> (started: UInt64, recovered: UInt64) = { _, _ in
      (0, 0)
    }
  var agyAdapterCommand: (@MainActor () -> HarnessAdapterCommand?)?

  static var standalone: Self {
    Self(
      timing: .default,
      scheduleTimer: wallClockTimer,
      refreshUsage: { _ in })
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
