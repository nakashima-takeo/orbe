import AppKit
import UniformTypeIdentifiers

extension WindowController {
  func showSettingsPalette() {
    presentSettingsPalette(preservePendingAdapterRetry: false)
  }

  private func presentSettingsPalette(preservePendingAdapterRetry: Bool) {
    guard !model.overlayMustStayOpen else { return }
    if model.overlay == .settingsPalette {
      model.settingsPalette?.focus()
      return
    }
    if !preservePendingAdapterRetry {
      MainActor.assumeIsolated {
        if !harnessRuntime.adapterCoordinator.hasActiveOperations {
          pendingAdapterRetryTab = nil
        }
      }
    }
    let openingWorkspace = current
    let values = ScopedSettingsValues(
      global: settingsStore.global,
      override: openingWorkspace.settingsOverride ?? SettingsLayer())
    let harnessContext = makeHarnessSettingsContext(for: openingWorkspace)
    let p = SettingsPaletteModel(
      values: values,
      fontNames: FontCatalog.names(),
      allFontNames: FontCatalog.allNames(),
      agents: agentLauncher.detectedCommands,
      localization: localization,
      update: updateState,
      loginItem: loginItem,
      cmdTapPermissionGranted: { CmdDoubleTapMonitor.globalMonitoringPermitted },
      hasResolvedCatalog: agentLauncher.hasResolvedCatalog,
      harnessContext: harnessContext,
      workspaceId: openingWorkspace.id)
    wireSettingsPaletteCallbacks(p, workspace: openingWorkspace)
    model.settingsPalette = p
    model.overlay = .settingsPalette
    p.startHarnessExtensionScan()
    loginItem?.refresh()
    p.focus()
    reconfirmFocusNextTick()
  }

  private func wireSettingsPaletteCallbacks(
    _ p: SettingsPaletteModel, workspace openingWorkspace: Workspace
  ) {
    p.onApply = { [weak self, weak openingWorkspace] change, scope in
      guard let self else { return }
      switch scope {
      case .global:
        self.applySetting(change, scope: .global)
      case .workspace:
        guard let openingWorkspace,
          self.workspaces.contains(where: { $0 === openingWorkspace })
        else { return }
        self.applySetting(change, scope: .workspace, target: openingWorkspace)
      }
    }
    p.onOpenAccessibilitySettings = {
      guard
        let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      else { return }
      ExternalOpener.open(url)
    }
    p.onSelectLanguage = { [weak self] language in
      guard let self else { return }
      self.localization.language = language
      self.onLanguageChanged?()
      self.refreshChrome()
      AppStatePersistence.update { $0.preferredLanguage = language.rawValue }
    }
    p.onPreviewSound = { [weak self] source, event, volume in
      guard let self else { return }
      guard let source else {
        self.soundPlayer.stopPreview()
        return
      }
      self.soundPlayer.play(source, event: event, volume: volume)
    }
    p.pickSoundFile = { [weak self] in
      let panel = NSOpenPanel()
      panel.allowsMultipleSelection = false
      panel.canChooseDirectories = false
      panel.allowedContentTypes = [.audio]
      let chosen = panel.runAppModal() == .OK ? panel.url : nil
      self?.model.settingsPalette?.focus()
      self?.reconfirmFocusNextTick()
      return chosen
    }
    p.importSoundFile = { SoundFileImporter.importFile(at: $0) }
    p.onDismiss = { [weak self] in self?.dismissPalette() }
  }

  func openHarnessAdapterSettings(
    focusing kind: HarnessAgentKind?,
    sourceTab: WorkspaceTab? = nil
  ) {
    guard !model.overlayMustStayOpen else { return }
    pendingAdapterRetryTab = sourceTab
    presentSettingsPalette(preservePendingAdapterRetry: true)
    model.settingsPalette?.openHarnessAdapters(focusing: kind)
  }

  func openHarnessFallbackSettings() {
    guard !model.overlayMustStayOpen else { return }
    presentSettingsPalette(preservePendingAdapterRetry: false)
    model.settingsPalette?.openSubpalette(.harnessFallback)
  }

  func settleSettingsPaletteEditing() {
    model.settingsPalette?.settleSubpalette()
  }

  private func makeHarnessSettingsContext(for openingWorkspace: Workspace) -> HarnessSettingsContext
  {
    let activeCwd = activeTab.map { resolveControlLocation(for: $0).cwd }
    let folder = HarnessRepositoryTarget.effectivePath(
      tabCwd: activeCwd, workspaceRootPath: openingWorkspace.rootPath)
    return MainActor.assumeIsolated {
      HarnessSettingsContext(
        configStore: harnessRuntime.configStore,
        workspaceId: openingWorkspace.id,
        workspaceName: openingWorkspace.name,
        repositoryTarget: HarnessRepositoryTarget.resolve(path: folder),
        folder: folder,
        adapterResolver: harnessRuntime.adapterResolver,
        adapterCoordinator: harnessRuntime.adapterCoordinator,
        resolveModelOptions: { [weak self] kind in
          guard let self else { return .empty }
          return HarnessModelCatalog.resolveOptions(
            for: kind, hubRegistry: self.harnessRuntime.hubRegistry)
        },
        resolveQuotaModelHints: { [weak self] in
          self?.harnessRuntime.hubRegistry.quotaModelHints(preferredHub: nil) ?? .empty
        },
        usageStore: harnessRuntime.usageStore,
        modelProbeStore: harnessRuntime.modelProbeStore,
        policySignals: harnessRuntime.policySignals)
    }
  }

  func applySetting(
    _ change: SettingChange, scope: SettingsScope, target: Workspace? = nil
  ) {
    let target = target ?? current
    switch scope {
    case .global:
      settingsStore.applyGlobal(change)
    case .workspace:
      guard SettingsRegistry.descriptor(change.id).allowsWorkspaceOverride else { return }
      var override = target.settingsOverride ?? SettingsLayer()
      override.apply(change)
      target.settingsOverride = override.isEmpty ? nil : override
      scheduleSave()
    }
    if scope == .global || target === current { applyActiveWorkspaceConfig() }
    if SettingsRegistry.customSoundSourceIDs.contains(change.id) { collectCustomSoundGarbage() }
    if let trigger = HarnessSettingsOrAdapterChangeTrigger.from(
      settingID: change.id, scope: scope, workspaceId: target.id)
    {
      MainActor.assumeIsolated {
        guard case .adapterCommandChanged(let kind, _, _) = trigger else {
          reconcileHarnessTabsAfterChange(trigger)
          return
        }
        let referenceWorkspace = adapterErrorReferenceWorkspace
        let affectsReference =
          scope == .workspace
          ? target === referenceWorkspace
          : referenceWorkspace.settingsOverride?[SettingKeys.harnessAdapterCommand(for: kind)]
            == nil
        if affectsReference {
          harnessRuntime.adapterCoordinator.clearError(for: kind)
        }
        reconcileHarnessTabsAfterChange(trigger)
        harnessRuntime.notifyFallbackPolicyChanged(.adapterConfiguration([kind]))
        if scope == .global || target === current {
          harnessRuntime.invalidateAdapterConfiguration(for: kind)
        } else {
          harnessRuntime.modelProbeStore.invalidateAdapterConfiguration(for: kind)
        }
      }
    }
  }

  private var adapterErrorReferenceWorkspace: Workspace {
    if model.overlay == .settingsPalette,
      let paletteWorkspaceId = model.settingsPalette?.workspaceId,
      let bound = workspaces.first(where: { $0.id == paletteWorkspaceId })
    {
      return bound
    }
    return current
  }

  func scheduleConfigReload() {
    pendingConfigReload?.cancel()
    let work = DispatchWorkItem { [weak self] in
      Ghostty.shared.reloadConfig()
      self?.syncWindowOpacity()
      self?.syncWindowBlur()
    }
    pendingConfigReload = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
  }
}
