import Foundation

extension HarnessPluginsSubpaletteController {
  func registeredPlugin(_ id: String) -> HarnessRegisteredPlugin? {
    config.extensions.registeredPlugins.first { $0.id == id }
  }

  func activateUpdateRow(_ id: String) {
    let coordinator = context.pluginCoordinator
    if let update = coordinator.manualUpdates[id] {
      update.progress.isCancelling = true
      update.task.cancel()
      return
    }
    errorMessage = nil
    updateResult = nil
    do {
      _ = try coordinator.update(id, origin: .palette)
    } catch {
      errorMessage = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    pendingSelection = .detail(.update)
    host.requestRebuild(refocus: false)
  }

  func followUpdate(of id: String) {
    guard let update = context.pluginCoordinator.manualUpdates[id],
      followedUpdate !== update.progress
    else { return }
    followedUpdate = update.progress
    Task { @MainActor [weak self] in
      let result = await update.task.result
      self?.finishUpdate(of: id, update.progress, result)
    }
  }

  private func finishUpdate(
    of id: String, _ progress: HarnessPluginProgress,
    _ result: Result<HarnessPluginUpdateResult, Error>
  ) {
    guard followedUpdate === progress else { return }
    followedUpdate = nil
    guard page == .detail(id) else { return }
    switch result {
    case .success(let result):
      errorMessage = nil
      updateResult = result
    case .failure(let error):
      let error = HarnessPluginError.normalized(error)
      errorMessage = error == .cancelled ? nil : error.message(host.localization.language)
    }
    pendingSelection = selectedDetailRow.map(PendingSelection.detail)
    host.requestRebuild(refocus: false)
  }
}
