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
    let asksPermission: Bool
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
      (installer?.state.setupFailure?.sentences(l10n)).map { joined($0, l10n: l10n) },
    ]
    let revocation =
      installer?.needsManualRevocation == true ? addingRevocation(to: [], l10n: l10n) : []
    let route = access.offersRelay ? access.contents?.route : nil
    let rows =
      messages.compactMap { $0.map { failure($0) } } + revocation
      + [
        acceptance(access, hasRouteRow: route != nil, l10n: l10n),
        register(access, asksPermission: page.asksPermission, l10n: l10n),
        route.map {
          self.route($0, status: access.status, opensPage: !access.devices.isEmpty, l10n: l10n)
        },
        access.relay.map { relay($0, hasNewProgram: settings.hasNewRelayProgram, l10n: l10n) },
        pushKey(settings, l10n: l10n),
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

  private static func register(
    _ access: RemoteAccess, asksPermission: Bool, l10n: LocalizationStore
  ) -> Row {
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
      .register, title, registerNote(asksPermission: asksPermission, l10n: l10n), chevron: true)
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
    _ kind: Kind, _ label: L10nKey, chevron: Bool = false, pinned: Bool = false, note: [String],
    l10n: LocalizationStore
  ) -> Row {
    noted(
      kind, l10n.string(label), joined(note, l10n: l10n), chevron: chevron, pinned: pinned)
  }

  static func noted(
    _ kind: Kind, _ title: String, _ note: String, isFailure: Bool = false, chevron: Bool,
    pinned: Bool = false
  ) -> Row {
    (
      kind,
      PaletteModel.RowItem(
        label: title, chevron: chevron, failure: isFailure, detail: note,
        customContent: AnyView(
          RemoteAccessActionRow(title: title, note: note, isFailure: isFailure, chevron: chevron)),
        pinned: pinned)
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
    let alternative: RemoteRoute?
    let relay: RelayInstallation?
    let needsManualRevocation: Bool
  }

  static func registration(_ page: RegistrationPage, l10n: LocalizationStore) -> [Row] {
    var rows = registration(page.state, page, l10n: l10n)
    guard !page.state.isAboutNumber else { return rows }
    if page.needsManualRevocation { rows = addingRevocation(to: rows, l10n: l10n) }
    if case .ready = page.state, !page.banner.isEmpty {
      rows.insert(prompt(page.banner, l10n: l10n), at: 0)
    }
    guard let route = page.alternative, page.state.offers(route) else { return rows }
    return rows + [alternative(route, hasRelay: page.relay != nil, l10n: l10n)]
  }

  private static func registration(
    _ state: RemoteRegistrationState, _ page: RegistrationPage, l10n: LocalizationStore
  ) -> [Row] {
    switch state {
    case .ready(_, let offer):
      let label = l10n.string(.settingsRemoteAccessCopy)
      let copied = "  " + l10n.string(.harnessMarkdownCopied)
      return registerFailure(of: offer, l10n: l10n) + [
        (.copy, PaletteModel.RowItem(label: page.isCopied ? label + copied : label))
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
    case .setup(let stage): return self.stage(stage, l10n: l10n)
    case .setupFailed(let failure):
      return setupFailure(failure, keepsDevices: false, l10n: l10n)
    case .relayFailed(let status, let offer):
      return registerFailure(of: offer, l10n: l10n) + relayFailure(status, page.relay, l10n: l10n)
    }
  }

  private static func relayFailure(
    _ status: RelayConnector.Status, _ relay: RelayInstallation?, l10n: LocalizationStore
  ) -> [Row] {
    let isMissing = status == .missing
    let message =
      isMissing
      ? l10n.string(.settingsRelayMissing) : statusText(.relay(status), l10n: l10n)
    guard let relay, isMissing || status == .refused else { return [failure(message)] }
    let note = isMissing ? L10nKey.settingsRelayReplaceNote : .settingsRelayReinstallNote
    return [failure(message), reinstall(relay, notes: [note], l10n: l10n)]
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
