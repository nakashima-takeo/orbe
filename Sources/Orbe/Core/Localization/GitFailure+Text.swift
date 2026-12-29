extension GitFailure {
  func text(_ l10n: LocalizationStore) -> String {
    switch self {
    case .timedOut, .hookTimedOut: return l10n.string(.gitTimedOut)
    case .hook(let name, let status, let output):
      let failure = l10n.format(.gitHookFailed, name, status)
      return output.isEmpty ? failure : "\(failure): \(output)"
    case .reason(let reason): return reason
    }
  }
}
