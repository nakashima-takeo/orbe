import Foundation

enum RelayStage: Equatable {
  case authorizing(account: String?, hasReturned: Bool)
  case installing
  case uninstalling
  case connecting(takesMinutes: Bool, isOverdue: Bool)

  @MainActor
  func sentences(_ l10n: LocalizationStore) -> [String] {
    switch self {
    case .authorizing(let account, let hasReturned):
      [
        account.map { l10n.format(.settingsRelayAccountAuthorizing, $0) }
          ?? l10n.string(.settingsRelayAuthorizing)
      ] + (hasReturned ? [l10n.string(.settingsRelayStuck)] : [])
    case .installing: [l10n.string(.settingsRelayInstalling)]
    case .uninstalling: [l10n.string(.settingsRelayUninstalling)]
    case .connecting(let takesMinutes, let isOverdue):
      [l10n.string(.settingsRelayConnecting)]
        + (takesMinutes ? [l10n.string(.settingsRelayTakesMinutes)] : [])
        + (isOverdue ? [l10n.string(.settingsRelayTryOtherNetwork)] : [])
    }
  }
}

struct RelaySetupFailure {
  let operation: RelayInstaller.Operation
  let reason: RelayFailure
  let leftover: String?

  var canRetry: Bool { reason != .unknownRelay }

  var canForget: Bool {
    switch reason {
    case .unknownRelay: true
    case .accountNotAuthorized: operation == .uninstall
    default: false
    }
  }

  @MainActor
  func sentences(_ l10n: LocalizationStore) -> [String] {
    let message =
      switch reason {
      case .receiverFailed(let reason): l10n.format(.settingsRelayReceiverFailed, reason)
      case .authorizationDenied: l10n.string(.settingsRelayDenied)
      case .authorizationTimedOut: l10n.string(.settingsRelayTimedOut)
      case .noAccount: l10n.string(.settingsRelayNoAccount)
      case .severalAccounts: l10n.string(.settingsRelaySeveralAccounts)
      case .accountNotAuthorized(let name): l10n.format(.settingsRelayAccountMissing, name)
      case .unknownRelay: l10n.string(.settingsRelayUnknown)
      case .unreachable: l10n.string(.settingsRelayUnreachable)
      case .rejected(let rejection):
        l10n.format(
          operation == .uninstall ? .settingsRelayUninstallRejected : .settingsRelayInstallRejected,
          rejection.text)
      case .notSaved(let reason): l10n.format(.settingsRelayNotSaved, reason)
      }
    return [leftover.map { l10n.format(.settingsRelayLeftover, message, $0) } ?? message]
      + (reason == .authorizationTimedOut ? [l10n.string(.settingsRelayStuck)] : [])
  }
}

extension RelayInstaller.State {
  var isRunning: Bool { if case .running = self { true } else { false } }

  func stage(in account: String?) -> RelayStage? {
    switch self {
    case .running(let operation, .authorizing(let hasReturned)):
      .authorizing(account: operation == .install ? nil : account, hasReturned: hasReturned)
    case .running(.uninstall, .working): .uninstalling
    case .running(_, .working): .installing
    case .idle, .done, .failed: nil
    }
  }

  var setupFailure: RelaySetupFailure? {
    guard case .failed(let operation, let reason, let leftover) = self else { return nil }
    return RelaySetupFailure(operation: operation, reason: reason, leftover: leftover)
  }
}
