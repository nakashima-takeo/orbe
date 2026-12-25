extension GitFailure {
  /// UI に出す文。git や hook が書いた理由は、そのまま見せる。
  func text(_ l10n: LocalizationStore) -> String {
    switch self {
    case .timedOut, .hookTimedOut: return l10n.string(.gitTimedOut)
    case .hook(let name, let status, let output):
      let failure = l10n.format(.gitHookFailed, name, status)
      return output.isEmpty ? failure : "\(failure)\n\(output)"
    case .reason(let reason): return reason
    }
  }
}
