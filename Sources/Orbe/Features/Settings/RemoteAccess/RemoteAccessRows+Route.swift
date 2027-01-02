import SwiftUI

extension RemoteAccessRows {
  static func route(
    _ route: RemoteRoute, status: RemoteAccess.Status, opensPage: Bool, l10n: LocalizationStore
  ) -> Row {
    noted(
      .route, l10n.string(.settingsRoute) + "  " + l10n.string(name(of: route)),
      isAboutRoute(status) ? statusText(status, l10n: l10n) : "", isFailure: isFailure(status),
      chevron: opensPage)
  }

  static func choicePage(
    in access: RemoteAccess, failure: RelaySetupFailure?, l10n: LocalizationStore
  ) -> [Row] {
    [
      failure.map { self.failure($0.text(l10n)) },
      prompt([l10n.string(.settingsRouteQuestion)], l10n: l10n),
      action(
        .registerBy(.relay), .settingsRouteRelay, chevron: true,
        note: access.relay == nil ? [.settingsRouteRelayNote] : [], l10n: l10n),
      action(
        .registerBy(.tailscale), .settingsRouteTailscale, chevron: true,
        note: [.settingsRouteTailscaleNote], l10n: l10n),
    ].compactMap(\.self)
  }

  static func changePage(
    to route: RemoteRoute, in access: RemoteAccess, errorMessage: String?,
    l10n: LocalizationStore
  ) -> [Row] {
    let asksPermission = route == .relay && access.relay == nil
    return [
      errorMessage.map { failure($0) },
      prompt(
        [
          l10n.format(.settingsRouteChangeNote, l10n.string(name(of: route))),
          l10n.string(access.isEnabled ? .settingsRouteChangeShowsCode : .settingsRouteScanLater),
        ], l10n: l10n),
      action(
        .changeRoute(route), .settingsRouteChange,
        note: asksPermission ? [.settingsRouteChangePermission] : [], l10n: l10n),
      (.close, PaletteModel.RowItem(label: l10n.string(.commonCancel))),
    ].compactMap(\.self)
  }

  static func prompt(_ sentences: [String], l10n: LocalizationStore) -> Row {
    let text = joined(sentences, l10n: l10n)
    return (
      .prompt,
      PaletteModel.RowItem(
        label: text, enabled: false, customContent: AnyView(RemoteAccessPromptRow(text: text)))
    )
  }

  private static func name(of route: RemoteRoute) -> L10nKey {
    switch route {
    case .relay: .settingsRouteRelay
    case .tailscale: .settingsRouteTailscale
    }
  }
}
