import Foundation

@MainActor
final class HarnessConfirmGuard {
  static let interval: TimeInterval = 0.35

  var monotonicNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  private var activatedAt: TimeInterval?

  var isActive: Bool {
    guard let activatedAt else { return false }
    return monotonicNow() - activatedAt < Self.interval
  }

  func arm() { activatedAt = monotonicNow() }

  func disarm() { activatedAt = nil }
}
