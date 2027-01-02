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

  static func choicePage(hasRelay: Bool, l10n: LocalizationStore) -> [Row] {
    [
      prompt([l10n.string(.settingsRouteQuestion)], l10n: l10n),
      action(
        .registerBy(.tailscale), .settingsRouteUsesTailscale, chevron: true,
        note: [l10n.string(.settingsRouteUsesTailscaleNote)], l10n: l10n),
      action(
        .registerBy(.relay), .settingsRouteNoTailscale, chevron: true,
        note: [registerNote(asksPermission: !hasRelay, l10n: l10n)], l10n: l10n),
    ]
  }

  static func alternative(
    _ route: RemoteRoute, hasRelay: Bool, l10n: LocalizationStore
  ) -> Row {
    var row =
      switch route {
      case .tailscale:
        action(
          .registerBy(.tailscale), .settingsRouteRegisterWithTailscale, pinned: true,
          note: [l10n.string(.settingsRouteRegisterWithTailscaleNote)], l10n: l10n)
      case .relay:
        action(
          .registerBy(.relay), .settingsRouteRegisterWithoutTailscale, pinned: true,
          note: [registerNote(asksPermission: !hasRelay, l10n: l10n)], l10n: l10n)
      }
    row.item.needsExplicitSelection = true
    return row
  }

  static func changePage(
    to route: RemoteRoute, hasRelay: Bool, errorMessage: String?, l10n: LocalizationStore
  ) -> [Row] {
    let change: L10nKey =
      route == .tailscale ? .settingsRouteChangeToTailscale : .settingsRouteChangeToRelay
    let asksPermission = route == .relay && !hasRelay
    return [
      errorMessage.map { failure($0) },
      prompt(
        [l10n.string(change), l10n.string(.settingsRouteChangeKeepsDevices)], l10n: l10n),
      action(
        .changeRoute(route), .settingsRouteChange,
        note: asksPermission ? [l10n.string(.settingsRelayPermission)] : [], l10n: l10n),
      (.close, PaletteModel.RowItem(label: l10n.string(.commonCancel))),
    ].compactMap(\.self)
  }

  static func registerNote(asksPermission: Bool, l10n: LocalizationStore) -> String {
    l10n.string(asksPermission ? .settingsRelayPermission : .settingsRemoteAccessRegisterNote)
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
