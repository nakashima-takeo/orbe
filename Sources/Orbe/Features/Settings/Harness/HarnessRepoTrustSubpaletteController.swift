import SwiftUI

@MainActor
final class HarnessRepoTrustSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessRepositoryTrust

  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  private let summary: HarnessExtensionSummarySession
  private(set) var config: HarnessConfigSnapshot
  private(set) var catalog: HarnessExtensionCatalog
  private(set) var errorMessage: String?
  private var listener: UUID?

  init(
    context: HarnessSettingsContext, host: SettingsSubpaletteHost,
    summary: HarnessExtensionSummarySession
  ) {
    self.context = context
    self.host = host
    self.summary = summary
    (config, catalog) = summary.loadNow()
    listener = summary.addListener { [weak self] kind in self?.handleExternalChange(kind) }
  }

  var model: HarnessRepositoryTrustModel {
    HarnessRepositoryTrustModel(
      context: context, config: config, catalog: catalog, errorMessage: errorMessage)
  }

  private var actions: HarnessRepositoryTrustActions {
    HarnessRepositoryTrustActions(context: context, summary: summary, l10n: host.localization)
  }

  private var state: HarnessRepositoryTrustModel.State {
    HarnessRepositoryTrustModel.state(target: context.repositoryTarget, config: config)
  }

  func render(into palette: PaletteModel) -> Int? {
    actions.render(
      model: model, breadcrumb: host.localization.string(.settingsHarnessRepoTrustBreadcrumb),
      into: palette,
      onTrust: { [weak self] in self?.trust() },
      onRevoke: { [weak self] in self?.revoke() })
    return nil
  }

  func handleActivate() { trust() }
  func handleDelete() { revoke() }
  func handleLeft() { host.returnToRoot() }

  func willLeave() {
    guard let listener else { return }
    summary.removeListener(listener)
    self.listener = nil
  }

  private func trust() {
    guard state == .untrusted, context.configStore.isAvailable else { return }
    errorMessage = actions.trust()
    reload()
  }

  private func revoke() {
    guard case .trusted = state, context.configStore.isAvailable else { return }
    errorMessage = actions.revoke()
    reload()
  }

  private func reload() {
    (config, catalog) = summary.loadNow()
    host.requestRebuild(refocus: true)
  }

  private func handleExternalChange(_ kind: HarnessConfigChangeKind) {
    switch kind {
    case .databaseFault, .trust, .pluginEnablement, .pluginRegistration:
      errorMessage = nil
      (config, catalog) = summary.loadNow()
      host.requestRebuild(refocus: false)
    case .fallbackPriorities, .fallbackPriorityNotes, .reservedPools, .manualSelection,
      .defaultEfforts:
      break
    }
  }
}
