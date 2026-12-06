import Foundation

extension BrowserLiveEngine {
  struct Config: Equatable, Sendable {
    let foregroundInterval: TimeInterval
    let backgroundVisibleInterval: TimeInterval
    let appearDebounce: TimeInterval
    let disappearDebounce: TimeInterval
    let retryDelays: [TimeInterval]
    let maxProbesPerScan: Int

    static let `default` = Config(
      foregroundInterval: 2.0,
      backgroundVisibleInterval: 5.0,
      appearDebounce: 0.8,
      disappearDebounce: 1.0,
      retryDelays: [2.0, 4.0, 8.0],
      maxProbesPerScan: 8)
  }

  struct ProbeRequest: Equatable, Sendable {
    let key: BrowserLiveObservedKey
    let displayHost: String
    let identity: BrowserLiveProcessIdentity
    let addresses: [BrowserLiveProbeAddress]
  }

  struct ProbeOutcome: Equatable, Sendable {
    let key: BrowserLiveObservedKey
    let identity: BrowserLiveProcessIdentity
    let result: BrowserLiveProbeResult
  }

  struct ScanUpdate: Equatable, Sendable {
    let probesToRun: [ProbeRequest]
    let snapshot: BrowserLiveObservedSnapshot
    let didSnapshotChange: Bool
  }

  struct ProbeApplyResult: Equatable, Sendable {
    let snapshot: BrowserLiveObservedSnapshot
    let didSnapshotChange: Bool
  }
}
