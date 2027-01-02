import Foundation

final class HarnessTurnState {
  let startedApprovalMode: String?
  let startedAt: Date
  let startedUptime: TimeInterval
  var cancelled: HarnessCancelCause?
  var forcedFailureReason: String?
  var isHandingOff = false
  var agyQuotaWarningDetected = false
  var agyTrailingChars = "\n"
  var isAwaitingResponse = true
  var unansweredPermissions = 0
  var steeringItemId: UUID?
  var steeringSettled: CheckedContinuation<Void, Never>?
  var steeredDeliveries: [HarnessDelivery] = []

  init(startedApprovalMode: String?, startedAt: Date, startedUptime: TimeInterval) {
    self.startedApprovalMode = startedApprovalMode
    self.startedAt = startedAt
    self.startedUptime = startedUptime
  }
}

struct HarnessTurnQuotaExceeded: Equatable, Sendable {
  enum Source: Equatable, Sendable {
    case acpError
    case agyWarningVerified(HarnessVerifiedAgyQuota)
  }

  let poolId: String?
  let meterId: String?
  let resetsAt: Date?
  let rateLimit: HarnessACPClaudeRateLimit?
  let source: Source
}

enum HarnessFallbackPhase: Equatable, Sendable {
  case launch
  case enteringRecovery
}

enum HarnessTurnFailureKind: Equatable, Sendable {
  case general
  case quotaExceeded(HarnessTurnQuotaExceeded)
  case fallbackExhausted(HarnessFallbackExhaustedDetail, phase: HarnessFallbackPhase)
}

struct HarnessTurnFailure: Equatable, Sendable {
  let message: String
  let kind: HarnessTurnFailureKind

  static func general(_ message: String) -> HarnessTurnFailure {
    HarnessTurnFailure(message: message, kind: .general)
  }
}

enum HarnessTurnResult: Equatable {
  case completed(HarnessTurnMeta)
  case cancelled(HarnessCancelCause)
  case failed(HarnessTurnFailure)
}

struct HarnessVerifiedAgyQuota: Equatable, Sendable {
  var quota: HarnessCLIQuota
  let querySerial: UInt64
}

enum HarnessAgyExhaustionVerification: Equatable, Sendable {
  case exhausted(verified: HarnessVerifiedAgyQuota, summary: HarnessQuotaExhaustionSummary)
  case notExhausted
  case inconclusive
}
