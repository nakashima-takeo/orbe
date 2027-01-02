import SwiftUI

extension RemoteAccessRows {
  static func relay(
    _ relay: RelayInstallation, hasNewProgram: Bool, l10n: LocalizationStore
  ) -> Row {
    let news = hasNewProgram ? [l10n.string(.settingsRelayNewProgram)] : []
    return noted(
      .relay, l10n.string(.settingsRelay), ([relay.account.name] + news).joined(separator: "・"),
      chevron: true)
  }

  struct RelayPage {
    let access: RemoteAccess
    let job: RelayInstaller.State
    let needsManualRevocation: Bool
  }

  static func relayPage(_ page: RelayPage, l10n: LocalizationStore) -> [Row] {
    let rows: [Row]
    if let stage = page.job.stage(in: page.access.relay?.account.name) {
      rows = self.stage(stage, l10n: l10n)
    } else if let failure = page.job.setupFailure {
      rows = setupFailure(failure, in: page.access, l10n: l10n)
    } else if page.access.relay != nil {
      let isMissing = page.access.isRelayMissing == true
      rows =
        (isMissing ? [self.failure(l10n.string(.settingsRelayMissing))] : []) + [
          reinstall(in: page.access, l10n: l10n),
          action(
            .deleteRelay, .settingsRelayDelete, note: notes(on: .uninstall, in: page.access),
            l10n: l10n),
        ]
    } else {
      rows = []
    }
    return page.needsManualRevocation ? addingRevocation(to: rows, l10n: l10n) : rows
  }

  static func stage(_ stage: RelayStage, l10n: LocalizationStore) -> [Row] {
    let sentences = stage.sentences(l10n)
    let status: Row = (
      .prompt,
      PaletteModel.RowItem(
        label: joined(sentences, l10n: l10n), enabled: false,
        customContent: AnyView(RelayStageView(sentences: sentences)))
    )
    guard case .authorizing(_, let isOverdue) = stage else { return [status] }
    return [
      status,
      action(.reopenBrowser, .settingsRelayReopen, note: [.settingsRelayReopenNote], l10n: l10n),
    ] + (isOverdue ? [openConnectedApplications(l10n: l10n)] : [])
  }

  static func setupFailure(
    _ failure: RelaySetupFailure, in access: RemoteAccess, l10n: LocalizationStore
  ) -> [Row] {
    [
      self.failure(failure.text(l10n)),
      failure.canRetry
        ? action(
          .retrySetup, .updateRetry, note: notes(on: failure.operation, in: access), l10n: l10n)
        : nil,
      failure.canForget
        ? action(
          .forgetRelay, .settingsRelayForget,
          note: [.settingsRelayForgetNote] + notes(on: .uninstall, in: access), l10n: l10n)
        : nil,
      failure.reason == .authorizationTimedOut ? openConnectedApplications(l10n: l10n) : nil,
    ].compactMap(\.self)
  }

  static func reinstall(in access: RemoteAccess, l10n: LocalizationStore) -> Row {
    action(
      .reinstallRelay, .settingsRelayReinstall, note: notes(on: .reinstall, in: access),
      l10n: l10n)
  }

  private static func notes(
    on operation: RelayInstaller.Operation, in access: RemoteAccess
  ) -> [L10nKey] {
    let losesDevices = access.route != .tailscale && !access.devices.isEmpty
    let loss: [L10nKey] = losesDevices ? [.settingsRelayDeletesDevices] : []
    switch operation {
    case .install: return []
    case .uninstall: return loss
    case .reinstall:
      switch access.isRelayMissing {
      case true?: return [.settingsRelayReplaceNote] + loss
      case nil where losesDevices:
        return [.settingsRelayReinstallNote, .settingsRelayReinstallDeletesDevices]
      default: return [.settingsRelayReinstallNote]
      }
    }
  }

  static func addingRevocation(to rows: [Row], l10n: LocalizationStore) -> [Row] {
    let link =
      rows.contains { $0.kind == .openConnectedApplications }
      ? [] : [openConnectedApplications(l10n: l10n)]
    return [failure(l10n.string(.settingsRelayNotRevoked))] + rows + link
  }

  private static func openConnectedApplications(l10n: LocalizationStore) -> Row {
    (
      .openConnectedApplications,
      PaletteModel.RowItem(label: l10n.string(.settingsRelayOpenConnectedApplications))
    )
  }
}
