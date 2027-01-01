import Foundation
import OrbeJobCore
import OrbeSessionLog

extension JobConversations {
  static let noUsableCandidate = "no candidate of the fallback priority can be used"

  static func reason(_ exhausted: HarnessFallbackExhaustedDetail, isPinned: Bool) -> String {
    let candidates = exhausted.candidates.map { candidate in
      let detail =
        switch candidate.reason {
        case .quotaExhausted(let pool, let reset):
          quota(pool, isUsedUp: true, until: reset.map(Date.init(millisSince1970:)))
        case .thresholdReached(let pool, _, let reset):
          quota(pool, isUsedUp: false, until: reset.map(Date.init(millisSince1970:)))
        case .manualRetryRequired: L10n.string(.harnessExhaustedReasonManualRetry, .en)
        case .poolReserved: reserved
        case .adapterUnavailable: "its CLI is unavailable"
        case .switchFailed(let detail): HarnessTextSanitizer.sanitizeTitle(detail)
        }
      return unusable(candidate.kind, candidate.model, detail)
    }
    return ((isPinned ? [] : [noUsableCandidate]) + candidates).joined(separator: "\n")
  }

  static func reason(_ unavailable: HarnessUnavailableEffort) -> String {
    let target = "\(unavailable.kind.rawValue)/\(unavailable.model)"
    let problem = "\"\(unavailable.effort)\" is not an effort of \(target)"
    return switch unavailable.selectable {
    case nil: "\(problem); remove effort to use the default of the model"
    case []?: "\(target) has no effort setting; remove effort"
    case let efforts?: "\(problem); its efforts are \(efforts.joined(separator: ", "))"
    }
  }

  func reason(_ evaluations: [HarnessCandidateEvaluation]) -> String {
    let isAdapterUnavailable = evaluations.contains {
      if case .adapterUnavailable = $0.unavailability { true } else { false }
    }
    return (evaluations.map(reason) + (isAdapterUnavailable ? [Self.adapterSettings] : []))
      .joined(separator: "\n")
  }

  func reason(_ evaluation: HarnessCandidateEvaluation) -> String {
    let detail: String? =
      switch evaluation.unavailability {
      case .adapterUnavailable(let error): adapterProblem(error)
      case .reserved: Self.reserved
      case .quotaReached where evaluation.requiresManualRetry:
        L10n.string(.harnessExhaustedReasonManualRetry, .en)
      case .quotaReached(_, let isHardLimit, let slot, let recoveryAt, _):
        Self.quota(
          slot.map(HarnessUsagePresentation.windowLabel), isUsedUp: isHardLimit, until: recoveryAt)
      case nil: nil
      }
    return Self.unusable(evaluation.kind, evaluation.model, detail)
  }

  func reason(_ error: HarnessAdapterError) -> String {
    "\(adapterProblem(error)) \(Self.adapterSettings)"
  }

  private func adapterProblem(_ error: HarnessAdapterError) -> String {
    let problem = error.localizedMessage(.en)
    guard error.isMissingAdapter else { return problem }
    let coordinator = runtime.adapterCoordinator
    let kinds = error.focusKind.map { [$0] } ?? HarnessAgentKind.allCases
    if let failure = kinds.compactMap({ coordinator.errorByKind[$0] }).first {
      return "\(problem) The installation failed: \(failure.localizedMessage(.en))"
    }
    if let failure = coordinator.registryError {
      return "\(problem) The Official Registry could not be read: \(failure.localizedMessage(.en))"
    }
    return problem
  }

  private static let adapterSettings = "Install or fix it in Settings > Harness > ACP Adapters."

  private static let reserved = "its quota is reserved"

  private static func quota(_ name: String?, isUsedUp: Bool, until recovery: Date?) -> String {
    [
      "the", name.map { HarnessTextSanitizer.sanitizeTitle($0) },
      isUsedUp ? "quota is used up" : "quota has reached the switch threshold",
      recovery.map { "until \(SessionEvent.iso8601($0))" },
    ].compactMap(\.self).joined(separator: " ")
  }

  private static func unusable(
    _ kind: HarnessAgentKind, _ model: String?, _ detail: String?
  ) -> String {
    let target = [kind.rawValue, model].compactMap(\.self).joined(separator: "/")
    return "\(target) cannot be used" + (detail.map { ": \($0)" } ?? "")
  }
}
