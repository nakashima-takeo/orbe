import SwiftUI

@MainActor
enum RemoteAccessRows {
  enum Kind: Equatable {
    case acceptance
    case register
    case route
    case relay
    case pushKey
    case devicesHeader
    case device(Data)
    case copy
    case renew
    case chooseKey
    case deleteKey
    case failure
    case prompt
    case registerBy(RemoteRoute)
    case changeRoute(RemoteRoute)
    case reinstallRelay
    case deleteRelay
    case forgetRelay
    case retrySetup
    case reopenBrowser
    case openConnectedApplications
    case pushStatus
    case unregister(Data)
    case decline(PendingRegistration.Candidate)
    case approve(PendingRegistration.Candidate)
    case close
  }

  typealias Row = (kind: Kind, item: PaletteModel.RowItem)

  struct ListPage {
    let settings: RemoteAccessSettings
    let errorMessage: String?
  }

  static func list(_ page: ListPage, l10n: LocalizationStore) -> [Row] {
    let settings = page.settings
    let access = settings.access
    let installer = settings.installer
    let messages = [
      access.saveError.map {
        l10n.format(.settingsRemoteAccessNotSaved, $0.localizedDescription)
      },
      page.errorMessage,
      installer?.state.setupFailure?.text(l10n),
    ]
    let revocation =
      installer?.needsManualRevocation == true ? addingRevocation(to: [], l10n: l10n) : []
    let route = access.offersRelay ? access.contents?.route : nil
    let rows =
      messages.compactMap { $0.map { failure($0) } } + revocation
      + [
        acceptance(access, hasRouteRow: route != nil, l10n: l10n),
        register(access, l10n: l10n),
        route.map {
          self.route($0, status: access.status, opensPage: !access.devices.isEmpty, l10n: l10n)
        },
        access.relay.map { relay($0, hasNewProgram: settings.hasNewRelayProgram, l10n: l10n) },
        hasPushKeyRow(settings) ? pushKey(settings, l10n: l10n) : nil,
      ].compactMap(\.self)
    guard !access.devices.isEmpty else { return rows }
    let header: Row = (
      .devicesHeader,
      PaletteModel.RowItem(
        label: l10n.string(.settingsRemoteAccessDevices).uppercased(), enabled: false,
        sectionHeader: true)
    )
    return rows + [header] + access.devices.map { self.device($0, in: access, l10n: l10n) }
  }

  private static func acceptance(
    _ access: RemoteAccess, hasRouteRow: Bool, l10n: LocalizationStore
  ) -> Row {
    let value = l10n.string(access.isEnabled ? .settingsToggleOn : .settingsToggleOff)
    let status = access.status
    let isShownByRoute = hasRouteRow && isAboutRoute(status)
    return (
      .acceptance,
      row(
        l10n.string(.settingsRemoteAccessAccept) + "  " + value,
        enabled: access.contents != nil, failure: !isShownByRoute && isFailure(status),
        detail: isShownByRoute ? nil : statusText(status, l10n: l10n))
    )
  }

  private static func register(_ access: RemoteAccess, l10n: LocalizationStore) -> Row {
    let title = l10n.string(.settingsRemoteAccessRegister)
    guard access.canRegister else {
      let isPaused = !access.isEnabled && !access.devices.isEmpty
      return (
        .register,
        row(
          title, chevron: true, enabled: false,
          detail: isPaused ? l10n.string(.settingsRemoteAccessRegisterPaused) : nil)
      )
    }
    return noted(
      .register, title, l10n.string(.settingsRemoteAccessRegisterNote), chevron: true)
  }

  private static func device(
    _ device: RegisteredDevice, in access: RemoteAccess, l10n: LocalizationStore
  ) -> Row {
    let isFailing = access.hasRepeatedFailures(device)
    return (
      .device(device.deviceKey),
      PaletteModel.RowItem(
        label: device.name, chevron: true, failure: isFailing,
        leading: isFailing ? warningMark : pushFailureMark(device),
        detail: isFailing
          ? l10n.string(.settingsRemoteAccessDeviceFailing)
          : deviceNote(device, now: access.date(), l10n: l10n))
    )
  }

  static func action(
    _ kind: Kind, _ label: L10nKey, chevron: Bool = false, note: [L10nKey],
    l10n: LocalizationStore
  ) -> Row {
    noted(
      kind, l10n.string(label), joined(note.map { l10n.string($0) }, l10n: l10n), chevron: chevron)
  }

  static func noted(
    _ kind: Kind, _ title: String, _ note: String, isFailure: Bool = false, chevron: Bool
  ) -> Row {
    (
      kind,
      PaletteModel.RowItem(
        label: title, chevron: chevron, failure: isFailure, detail: note,
        customContent: AnyView(
          RemoteAccessActionRow(title: title, note: note, isFailure: isFailure, chevron: chevron)))
    )
  }

  static func joined(_ sentences: [String], l10n: LocalizationStore) -> String {
    sentences.joined(separator: l10n.language == .ja ? "" : " ")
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

  struct RegistrationPage {
    let state: RemoteRegistrationState
    let isCopied: Bool
    let banner: [String]
    let access: RemoteAccess
    let needsManualRevocation: Bool
  }

  static func registration(_ page: RegistrationPage, l10n: LocalizationStore) -> [Row] {
    var rows = registration(page.state, page, l10n: l10n)
    guard !page.state.isAboutNumber else { return rows }
    if page.needsManualRevocation { rows = addingRevocation(to: rows, l10n: l10n) }
    guard case .ready = page.state else { return rows }
    let banner = page.banner.isEmpty ? [] : [prompt(page.banner, l10n: l10n)]
    return banner + rows + [copy(isCopied: page.isCopied, l10n: l10n)]
  }

  private static func copy(isCopied: Bool, l10n: LocalizationStore) -> Row {
    let label = l10n.string(.settingsRemoteAccessCopy)
    let copied = "  " + l10n.string(.harnessMarkdownCopied)
    return (
      .copy,
      PaletteModel.RowItem(
        label: isCopied ? label + copied : label,
        detail: l10n.string(.settingsRemoteAccessCopyNote), pinned: true,
        needsExplicitSelection: true)
    )
  }

  private static func registration(
    _ state: RemoteRegistrationState, _ page: RegistrationPage, l10n: LocalizationStore
  ) -> [Row] {
    switch state {
    case .ready(_, let offer): return registerFailure(of: offer, l10n: l10n)
    case .unavailable(_, let offer): return registerFailure(of: offer, l10n: l10n)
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
    case .setup(let stage): return self.stage(stage, l10n: l10n)
    case .setupFailed(let failure):
      return setupFailure(failure, in: page.access, l10n: l10n)
    case .relayFailed(let status, let offer):
      return registerFailure(of: offer, l10n: l10n)
        + relayFailure(status, in: page.access, l10n: l10n)
    }
  }

  private static func relayFailure(
    _ status: RelayConnector.Status, in access: RemoteAccess, l10n: LocalizationStore
  ) -> [Row] {
    let reason: L10nKey? =
      switch status {
      case .missing: .settingsRelayMissing
      case .refused: .settingsRelayRefused
      case .connecting, .waiting, .unreachable, .limitReached: nil
      }
    guard let reason else { return [failure(statusText(.relay(status), l10n: l10n))] }
    return [failure(l10n.string(reason)), reinstall(in: access, l10n: l10n)]
  }

  private static func registerFailure(
    of offer: RegistrationOffer?, l10n: LocalizationStore
  ) -> [Row] {
    offer?.saveFailure.map { [failure(l10n.format(.settingsRemoteAccessRegisterNotSaved, $0))] }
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
