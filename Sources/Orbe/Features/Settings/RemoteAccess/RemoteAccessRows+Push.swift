import SwiftUI

extension RemoteAccessRows {
  static func hasPushKeyRow(_ settings: RemoteAccessSettings) -> Bool {
    settings.canPush && (!settings.access.devices.isEmpty || settings.pushKeys.key != nil)
  }

  static func pushKey(_ settings: RemoteAccessSettings, l10n: LocalizationStore) -> Row {
    let problem = rejection(of: settings, l10n: l10n)
    let value: L10nKey = settings.pushKeys.key == nil ? .settingsPushKeyNone : .settingsPushKeySet
    return (
      .pushKey,
      PaletteModel.RowItem(
        label: l10n.string(.settingsPushKey), chevron: true, failure: problem != nil,
        detail: problem ?? l10n.string(value))
    )
  }

  static func pushKeyPage(
    _ settings: RemoteAccessSettings, errorMessage: String?, l10n: LocalizationStore
  ) -> [Row] {
    let problem = errorMessage ?? rejection(of: settings, l10n: l10n)
    let choose: Row = (
      .chooseKey,
      PaletteModel.RowItem(
        label: l10n.string(.settingsPushKeyChoose), detail: keyId(settings.pushKeys, l10n: l10n))
    )
    let delete: Row? = settings.pushKeys.key.map { _ in
      (
        .deleteKey,
        PaletteModel.RowItem(
          label: l10n.string(.settingsPushKeyDelete),
          detail: l10n.string(.settingsPushKeyDeleteNote))
      )
    }
    return [problem.map { failure($0) }, choose, delete].compactMap(\.self)
  }

  static func keyFailure(
    _ error: any Error, otherwise message: L10nKey, l10n: LocalizationStore
  ) -> String {
    switch error {
    case PushKey.ImportFailure.unknownId: l10n.string(.settingsPushKeyUnknownId)
    case PushKey.ImportFailure.unreadable: l10n.string(.settingsPushKeyUnreadable)
    default: l10n.format(message, error.localizedDescription)
    }
  }

  static func pushStatus(
    _ push: PushRegistration?, now: Date, l10n: LocalizationStore
  ) -> Row {
    let ago = { (date: Date) in ElapsedText.ago(date, now: now, language: l10n.language) }
    let text: String
    var isFailure = false
    if let push, push.destination == nil {
      text = l10n.string(.settingsPushDestinationInvalid)
      isFailure = true
    } else if let failure = push?.failure {
      text = l10n.format(
        .settingsPushFailed, ago(failure.at.date), reasonText(failure.reason, l10n: l10n))
      isFailure = true
    } else if let last = push?.lastSentAt {
      text = l10n.format(.settingsPushLastSent, ago(last.date))
    } else {
      text = l10n.string(push == nil ? .settingsPushNoDestination : .settingsPushNothingSent)
    }
    return (
      .pushStatus,
      row(l10n.string(.settingsPushStatus), enabled: false, failure: isFailure, detail: text)
    )
  }

  static func pushFailureMark(_ device: RegisteredDevice) -> AnyView? {
    guard let failure = device.push?.failure, !failure.isKeyRejected else { return nil }
    return warningMark
  }

  static var warningMark: AnyView {
    AnyView(MarkGlyph(kind: .warning, color: Color.theme.danger))
  }

  private static func keyId(_ keys: PushKeyStore, l10n: LocalizationStore) -> String? {
    keys.key.map { l10n.format(.settingsPushKeyId, $0.id) }
  }

  private static func rejection(
    of settings: RemoteAccessSettings, l10n: LocalizationStore
  ) -> String? {
    settings.access.devices.lazy.compactMap(\.push?.failure).first(where: \.isKeyRejected).map {
      l10n.format(.settingsPushKeyRejected, reasonText($0.reason, l10n: l10n))
    }
  }

  private static func reasonText(_ reason: String, l10n: LocalizationStore) -> String {
    switch reason {
    case "InvalidProviderToken": l10n.string(.settingsPushReasonInvalidKey)
    case "BadEnvironmentKeyIdInToken": l10n.string(.settingsPushReasonOtherEnvironment)
    case "TopicDisallowed", "Forbidden": l10n.string(.settingsPushReasonOtherApp)
    case "ExpiredProviderToken": l10n.string(.settingsPushReasonClock)
    default: reason
    }
  }
}
