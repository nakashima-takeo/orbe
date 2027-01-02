import SwiftUI

@MainActor
enum RemoteAccessRows {
  enum Kind: Equatable {
    case acceptance
    case register
    case pushKey
    case devicesHeader
    case device(Data)
    case copy
    case renew
    case chooseKey
    case deleteKey
    case failure
    case pushStatus
    case unregister(Data)
    case decline(PendingRegistration.Candidate)
    case approve(PendingRegistration.Candidate)
    case close
  }

  typealias Row = (kind: Kind, item: PaletteModel.RowItem)

  static func list(_ settings: RemoteAccessSettings, l10n: LocalizationStore) -> [Row] {
    let access = settings.access
    let saveFailure = access.saveError.map { error in
      failure(l10n.format(.settingsRemoteAccessNotSaved, error.localizedDescription))
    }
    var rows = [
      saveFailure, acceptance(access, l10n: l10n), register(access, l10n: l10n),
      pushKey(settings, l10n: l10n),
    ].compactMap(\.self)
    guard !access.devices.isEmpty else { return rows }
    rows.append(
      (
        .devicesHeader,
        PaletteModel.RowItem(
          label: l10n.string(.settingsRemoteAccessDevices).uppercased(), enabled: false,
          sectionHeader: true)
      ))
    let now = access.date()
    rows += access.devices.map { device in
      (
        .device(device.deviceKey),
        PaletteModel.RowItem(
          label: device.name, chevron: true, leading: pushFailureMark(device),
          detail: deviceNote(device, now: now, l10n: l10n))
      )
    }
    return rows
  }

  private static func acceptance(_ access: RemoteAccess, l10n: LocalizationStore) -> Row {
    let value = l10n.string(access.isEnabled ? .settingsToggleOn : .settingsToggleOff)
    let isFailure =
      switch access.status {
      case .portInUse, .failed: true
      case .off, .noDevice, .listening, .noTailnet: false
      }
    return (
      .acceptance,
      row(
        l10n.string(.settingsRemoteAccessAccept) + "  " + value,
        enabled: access.contents != nil, failure: isFailure,
        detail: statusText(access.status, l10n: l10n))
    )
  }

  private static func register(_ access: RemoteAccess, l10n: LocalizationStore) -> Row {
    let isPaused = !access.isEnabled && !access.devices.isEmpty
    return (
      .register,
      row(
        l10n.string(.settingsRemoteAccessRegister), chevron: true, enabled: access.canRegister,
        detail: isPaused ? l10n.string(.settingsRemoteAccessRegisterPaused) : nil)
    )
  }

  static func row(
    _ label: String, chevron: Bool = false, enabled: Bool, failure: Bool = false, detail: String?
  ) -> PaletteModel.RowItem {
    var item = PaletteModel.RowItem(
      label: label, chevron: chevron, enabled: enabled, failure: failure, detail: detail)
    if !enabled {
      item.customContent = AnyView(
        RemoteAccessNoteRow(title: label, note: detail, isFailure: failure))
    }
    return item
  }

  static func registration(
    _ state: RemoteRegistrationState, isCopied: Bool, l10n: LocalizationStore
  ) -> [Row] {
    switch state {
    case .ready(_, let offer):
      let label = l10n.string(.settingsRemoteAccessCopy)
      let copied = "  " + l10n.string(.harnessMarkdownCopied)
      return registerFailure(of: offer, l10n: l10n) + [
        (.copy, PaletteModel.RowItem(label: isCopied ? label + copied : label))
      ]
    case .confirming(let candidate, _):
      return [
        (
          .decline(candidate),
          PaletteModel.RowItem(
            label: l10n.string(.settingsRemoteAccessDecline),
            detail: l10n.string(.settingsRemoteAccessDifferentCode))
        ),
        (
          .approve(candidate),
          PaletteModel.RowItem(
            label: l10n.string(.settingsRemoteAccessApprove),
            detail: l10n.string(.settingsRemoteAccessSameCode))
        ),
      ]
    case .registered(let candidate):
      return [
        unregister(
          candidate.deviceKey.compressedRepresentation,
          note: .settingsRemoteAccessHadDifferentCode, l10n: l10n),
        (.close, PaletteModel.RowItem(label: l10n.string(.settingsRemoteAccessClose))),
      ]
    case .ended:
      return [(.renew, PaletteModel.RowItem(label: l10n.string(.settingsRemoteAccessRenew)))]
    case .failed(let message):
      return [
        failure(message), (.renew, PaletteModel.RowItem(label: l10n.string(.updateRetry))),
      ]
    case .unavailable(_, let offer): return registerFailure(of: offer, l10n: l10n)
    }
  }

  private static func registerFailure(of offer: RegistrationOffer, l10n: LocalizationStore) -> [Row]
  {
    offer.saveFailure.map { [failure(l10n.format(.settingsRemoteAccessRegisterNotSaved, $0))] }
      ?? []
  }

  private static func unregister(_ key: Data, note: L10nKey, l10n: LocalizationStore) -> Row {
    (
      .unregister(key),
      PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessPluginUnregister), detail: l10n.string(note))
    )
  }

  static func device(
    _ device: RegisteredDevice, now: Date, l10n: LocalizationStore
  ) -> [Row] {
    [
      pushStatus(device.push, now: now, l10n: l10n),
      unregister(device.deviceKey, note: .settingsRemoteAccessUnregisterNote, l10n: l10n),
    ]
  }

  static func failure(_ message: String) -> Row {
    (.failure, PaletteModel.RowItem(label: message, enabled: false, failure: true))
  }

  static func deviceNote(
    _ device: RegisteredDevice, now: Date, l10n: LocalizationStore
  ) -> String {
    let registered = ElapsedText.ago(device.registeredAt.date, now: now, language: l10n.language)
    let connected =
      device.lastConnectedAt.map { ElapsedText.ago($0.date, now: now, language: l10n.language) }
      ?? l10n.string(.settingsRemoteAccessNeverConnected)
    return l10n.format(.settingsRemoteAccessDeviceNote, registered, connected)
  }

  static func statusText(_ status: RemoteAccess.Status, l10n: LocalizationStore) -> String {
    switch status {
    case .off: l10n.string(.settingsRemoteAccessOff)
    case .noDevice: l10n.string(.settingsRemoteAccessNoDevice)
    case .listening(let port): l10n.format(.settingsRemoteAccessListening, Int(port))
    case .noTailnet: l10n.string(.settingsRemoteAccessNoTailnet)
    case .portInUse(let port): l10n.format(.settingsRemoteAccessPortInUse, Int(port))
    case .failed(let reason): l10n.format(.settingsRemoteAccessFailed, reason)
    }
  }
}

private struct RemoteAccessNoteRow: View {
  let title: String
  let note: String?
  let isFailure: Bool

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .layoutPriority(1)
      if let note {
        fontResolver.text(note, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(isFailure ? Color.theme.danger : Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
