import Foundation

extension HarnessPluginsSubpaletteController {
  func registeredPlugin(_ id: String) -> HarnessRegisteredPlugin? {
    config.extensions.registeredPlugins.first { $0.id == id }
  }

  func activateUpdateRow(_ id: String) {
    let coordinator = context.pluginCoordinator
    if let update = coordinator.manualUpdates[id], shownUpdate === update.progress {
      update.progress.isCancelling = true
      update.task.cancel()
      return
    }
    errorMessage = nil
    do {
      _ = try coordinator.update(id)
    } catch {
      errorMessage = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    pendingSelection = .detail(.update)
    host.requestRebuild(refocus: false)
  }
}
