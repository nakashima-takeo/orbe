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
    let relay: RelayInstallation?
    let job: RelayInstaller.State
    let isMissing: Bool?
    let keepsDevices: Bool
    let hasDevices: Bool
    let needsManualRevocation: Bool
  }

  static func relayPage(_ page: RelayPage, l10n: LocalizationStore) -> [Row] {
    let rows: [Row]
    if let stage = page.job.stage(in: page.relay?.account.name) {
      rows = self.stage(stage, l10n: l10n)
    } else if let failure = page.job.setupFailure {
      rows = setupFailure(failure, keepsDevices: page.keepsDevices, l10n: l10n)
    } else if let relay = page.relay {
      rows =
        (page.isMissing == true ? [self.failure(l10n.string(.settingsRelayMissing))] : []) + [
          reinstall(relay, notes: reinstallNotes(page), l10n: l10n),
          delete(relay, keepsDevices: page.keepsDevices, l10n: l10n),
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
    guard case .authorizing(_, let hasReturned) = stage else { return [status] }
    let reopen = action(
      .reopenBrowser, .settingsRelayReopen, note: [l10n.string(.settingsRelayReopenNote)],
      l10n: l10n)
    return [status, reopen] + (hasReturned ? [openConnectedApplications(l10n: l10n)] : [])
  }

  static func setupFailure(
    _ failure: RelaySetupFailure, keepsDevices: Bool, l10n: LocalizationStore
  ) -> [Row] {
    let forgetNotes: [L10nKey] =
      [.settingsRelayForgetNote] + (keepsDevices ? [] : [.settingsRelayForgetsDevices])
    return [
      self.failure(joined(failure.sentences(l10n), l10n: l10n)),
      failure.canRetry
        ? (.retrySetup, PaletteModel.RowItem(label: l10n.string(.updateRetry))) : nil,
      failure.canForget
        ? action(
          .forgetRelay, .settingsRelayForget, note: forgetNotes.map { l10n.string($0) }, l10n: l10n)
        : nil,
      failure.reason == .authorizationTimedOut ? openConnectedApplications(l10n: l10n) : nil,
    ].compactMap(\.self)
  }

  private static func reinstallNotes(_ page: RelayPage) -> [L10nKey] {
    switch page.isMissing {
    case true? where !page.keepsDevices: [.settingsRelayReplaceNote]
    case nil where !page.keepsDevices && page.hasDevices:
      [.settingsRelayReinstallNote, .settingsRelayReinstallDeletesDevices]
    default: [.settingsRelayReinstallNote]
    }
  }

  static func reinstall(
    _ relay: RelayInstallation, notes: [L10nKey], l10n: LocalizationStore
  ) -> Row {
    action(
      .reinstallRelay, .settingsRelayReinstall,
      note: notes.map { l10n.string($0) }
        + [l10n.format(.settingsRelayAccountPermission, relay.account.name)], l10n: l10n)
  }

  private static func delete(
    _ relay: RelayInstallation, keepsDevices: Bool, l10n: LocalizationStore
  ) -> Row {
    action(
      .deleteRelay, .settingsRelayDelete,
      note: [l10n.string(.settingsRelayDeleteNote)]
        + (keepsDevices ? [] : [l10n.string(.settingsRelayDeletesDevices)])
        + [l10n.format(.settingsRelayAccountPermission, relay.account.name)], l10n: l10n)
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
