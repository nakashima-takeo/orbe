import Foundation

extension RemoteAccessRows {
  static func isAboutRoute(_ status: RemoteAccess.Status) -> Bool {
    switch status {
    case .off, .noDevice: false
    case .listening, .noTailnet, .portInUse, .failed, .relay: true
    }
  }

  static func isFailure(_ status: RemoteAccess.Status) -> Bool {
    switch status {
    case .off, .noDevice, .listening, .noTailnet: false
    case .portInUse, .failed: true
    case .relay(let status): status.isFailure
    }
  }

  static func statusText(_ status: RemoteAccess.Status, l10n: LocalizationStore) -> String {
    switch status {
    case .off: l10n.string(.settingsRemoteAccessOff)
    case .noDevice: l10n.string(.settingsRemoteAccessNoDevice)
    case .listening(let port): l10n.format(.settingsRemoteAccessListening, Int(port))
    case .noTailnet: l10n.string(.settingsRemoteAccessNoTailnet)
    case .portInUse(let port): l10n.format(.settingsRemoteAccessPortInUse, Int(port))
    case .failed(let reason): l10n.format(.settingsRemoteAccessFailed, reason)
    case .relay(let status): relayText(status, l10n: l10n)
    }
  }

  private static func relayText(
    _ status: RelayConnector.Status, l10n: LocalizationStore
  ) -> String {
    switch status {
    case .connecting: l10n.string(.settingsRemoteAccessRelayConnecting)
    case .waiting: l10n.string(.settingsRemoteAccessRelayWaiting)
    case .unreachable: l10n.string(.settingsRemoteAccessRelayUnreachable)
    case .missing: l10n.string(.settingsRemoteAccessRelayMissing)
    case .refused: l10n.string(.settingsRemoteAccessRelayRefused)
    case .limitReached:
      l10n.format(.settingsRemoteAccessRelayLimitReached, limitResetTime(l10n.language))
    }
  }

  // Cloudflare の無料枠は、UTC の 0 時に戻る。
  static func limitResetTime(
    _ language: Language, after now: Date = Date(), in timeZone: TimeZone = .current
  ) -> String {
    let day: TimeInterval = 24 * 60 * 60
    let reset = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / day).rounded(.up) * day)
    let hasMinutes = timeZone.secondsFromGMT(for: reset) % 3600 != 0
    let formatter = DateFormatter()
    formatter.locale = language.dateLocale
    formatter.timeZone = timeZone
    formatter.dateFormat =
      switch language {
      case .ja: hasMinutes ? "a K 時 m 分" : "a K 時"
      case .en: hasMinutes ? "h:mm a" : "h a"
      }
    return formatter.string(from: reset)
  }
}
