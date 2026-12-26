import AppKit
import UniformTypeIdentifiers

extension WindowController {
  func showSettingsPalette() {
    presentSettingsPalette(preservePendingAdapterRetry: false)
  }

  private func presentSettingsPalette(
    preservePendingAdapterRetry: Bool, initialScope: SettingsScope = .global
  ) {
    guard !model.overlay.isModal else { return }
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
      scope: initialScope,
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
      cmdTapPermissionGranted: { CmdDoubleTapMonitor.globalMonitoringPermitted },
      hasResolvedCatalog: agentLauncher.hasResolvedCatalog,
      harnessContext: harnessContext,
      workspaceId: openingWorkspace.id)
    wireSettingsPaletteCallbacks(p, workspace: openingWorkspace)
    model.settingsPalette = p
    model.overlay = .settingsPalette
    p.startHarnessExtensionScan()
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
      NSWorkspace.shared.open(url)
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
    guard !model.overlay.isModal else { return }
    pendingAdapterRetryTab = sourceTab
    presentSettingsPalette(preservePendingAdapterRetry: true)
    model.settingsPalette?.openHarnessAdapters(focusing: kind)
  }

  func openHarnessFallbackSettings(for tab: WorkspaceTab) {
    guard !model.overlay.isModal else { return }
    let workspace = store.workspaceIndex(of: tab).map { workspaces[$0] } ?? current
    let overridesConditions = ScopedSettingsValues.harnessFallbackConditionIDs.contains {
      workspace.settingsOverride?.value($0) != nil
    }
    let overridesPriority = MainActor.assumeIsolated {
      let configStore = harnessRuntime.configStore
      return configStore.isAvailable
        && configStore.snapshot().fallback.workspaceChains[workspace.id] != nil
    }
    presentSettingsPalette(
      preservePendingAdapterRetry: false,
      initialScope: overridesConditions || overridesPriority ? .workspace : .global)
    model.settingsPalette?.openHarnessFallback()
  }

  func settleSettingsPaletteEditing() {
    model.settingsPalette?.settleSubpalette()
  }

  private func makeHarnessSettingsContext(for openingWorkspace: Workspace) -> HarnessSettingsContext
  {
    let activeCwd = activeTab.map { resolveControlLocation(for: $0).cwd }
    let target = HarnessRepositoryTarget.resolve(
      tabCwd: activeCwd, workspaceRootPath: openingWorkspace.rootPath)
    return MainActor.assumeIsolated {
      HarnessSettingsContext(
        configStore: harnessRuntime.configStore,
        workspaceId: openingWorkspace.id,
        workspaceName: openingWorkspace.name,
        repositoryTarget: target,
        adapterResolver: harnessRuntime.adapterResolver,
        adapterCoordinator: harnessRuntime.adapterCoordinator,
        resolveModelOptions: { [weak self] kind in
          guard let self else { return .empty }
          return HarnessModelCatalog.resolveOptions(
            for: kind, hubRegistry: self.harnessRuntime.hubRegistry)
        },
        resolveQuotaModelHints: { [weak self, weak openingWorkspace] in
          guard let self else { return .empty }
          let tab = openingWorkspace?.selectedTab ?? self.activeTab
          let hub: HarnessHub?
          if case .live(let liveHub) = tab?.harnessBody?.binding {
            hub = liveHub
          } else {
            hub = nil
          }
          return self.harnessRuntime.hubRegistry.quotaModelHints(preferredHub: hub)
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
