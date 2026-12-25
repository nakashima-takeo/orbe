import Foundation

extension HarnessRuntime {
  /// 検出できた CLI のうち、アダプタが未導入のものを導入する。対象が無ければ通信しない。
  func installMissingAdapters(forDetected detected: Set<HarnessAgentKind>) {
    guard !autoInstallTargets(in: detected).isEmpty,
      let registryCheck = adapterCoordinator.fetchRegistry()
    else { return }
    Task { @MainActor [weak self] in
      guard await registryCheck.value, let self else { return }
      // 確認の間に、利用者が導入・削除・カスタムコマンドの設定をしていることがある。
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

  /// どれか 1 つの workspace で未導入か。CLI のカスタムコマンドが同じ workspace は診断結果も同じになるので、
  /// コマンドごとに 1 回だけ調べる。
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

  /// `npx` 配布は、この Mac に Node.js と `npm` がそろっているときだけ導入できる。
  private func canInstall(_ entry: HarnessRegistryEntry) -> Bool {
    guard case .npx = entry.distribution else { return true }
    return HarnessNodeToolchain.resolve(in: adapterResolver.pathProvider())
      .missingForNPXInstall.isEmpty
  }
}
