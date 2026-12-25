import Foundation

extension HarnessRuntime {
  func installMissingAdapters(forDetected detected: Set<HarnessAgentKind>) {
    guard !autoInstallTargets(in: detected).isEmpty,
      let registryCheck = adapterCoordinator.fetchRegistry()
    else { return }
    Task { @MainActor [weak self] in
      guard await registryCheck.value, let self else { return }
      let entries = self.autoInstallTargets(in: detected).compactMap {
        self.adapterCoordinator.registrySnapshot?.entry(for: $0)
      }
      self.adapterCoordinator.installAutomatically(entries.filter(self.canInstall))
    }
  }

  private func autoInstallTargets(in detected: Set<HarnessAgentKind>) -> [HarnessAgentKind] {
    guard installsAdaptersAutomatically, !isTerminating, adapterCoordinator.canMutateAdapters
    else { return [] }
    let declined = Set(AppStatePersistence.load()?.declinedHarnessAdapters ?? [])
    let candidates = HarnessAgentKind.allCases.filter {
      detected.contains($0) && !declined.contains($0.rawValue)
        && !adapterCoordinator.isOperationActive(for: $0)
    }
    guard !candidates.isEmpty else { return [] }
    let settings = allWorkspaceSettings()
    let path = adapterResolver.pathProvider()
    return candidates.filter { isMissing($0, inAnyOf: settings, path: path) }
  }

  private func isMissing(
    _ kind: HarnessAgentKind, inAnyOf settings: [EffectiveSettings], path: String
  ) -> Bool {
    var inspectedCommands: Set<String?> = []
    return settings.contains { settings in
      guard
        inspectedCommands.insert(settings[SettingKeys.harnessAdapterCommand(for: kind)]).inserted
      else { return false }
      let status = adapterResolver.inspect(
        for: kind, settings: settings, installingKinds: adapterCoordinator.installingKinds,
        path: path)
      return status.resolutionError == .adapterNotInstalled(kind)
    }
  }

  private func canInstall(_ entry: HarnessRegistryEntry) -> Bool {
    guard case .npx = entry.distribution else { return true }
    return HarnessNodeToolchain.resolve(in: adapterResolver.pathProvider())
      .missingForNPXInstall.isEmpty
  }
}
