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
          session.pendingAdapterRetryTab = nil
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
      remoteAccess: remoteAccessSettings,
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

  private var remoteAccessSettings: RemoteAccessSettings? {
    guard let remoteAccess, let pushKeys else { return nil }
    return RemoteAccessSettings(
      access: remoteAccess, pushKeys: pushKeys,
      chooseKeyFile: { [weak self] in
        self?.chooseForSettings {
          $0.allowedContentTypes = [UTType(filenameExtension: "p8")].compactMap(\.self)
        }
      })
  }

  private func wireSettingsPaletteCallbacks(
    _ p: SettingsPaletteModel, workspace openingWorkspace: Workspace
  ) {
    p.onApply = { [weak self, weak openingWorkspace] change, scope in
      guard let self else { return }
      switch scope {
      case .global:
        self.session.applySetting(change, scope: .global)
      case .workspace:
        guard let openingWorkspace,
          self.workspaces.contains(where: { $0 === openingWorkspace })
        else { return }
        self.session.applySetting(change, scope: .workspace, target: openingWorkspace)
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
      self.session.setLanguage(language)
      self.onLanguageChanged?()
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
      self?.chooseForSettings { $0.allowedContentTypes = [.audio] }
    }
    p.importSoundFile = { SoundFileImporter.importFile(at: $0) }
    p.onDismiss = { [weak self] in self?.dismissPalette() }
  }

  private func chooseForSettings(_ configure: (NSOpenPanel) -> Void) -> URL? {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    configure(panel)
    let chosen = panel.runAppModal() == .OK ? panel.url : nil
    model.settingsPalette?.focus()
    reconfirmFocusNextTick()
    return chosen
  }

  func openHarnessAdapterSettings(
    focusing kind: HarnessAgentKind?,
    sourceTab: WorkspaceTab? = nil
  ) {
    guard !model.overlayMustStayOpen else { return }
    session.pendingAdapterRetryTab = sourceTab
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
    let activeCwd = activeTab.map { session.effectiveLocation(of: $0).cwd }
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
        pluginCoordinator: harnessRuntime.pluginCoordinator,
        choosePluginFolder: { [weak self] in
          self?.chooseForSettings {
            $0.canChooseFiles = false
            $0.canChooseDirectories = true
          }
        },
        resolveModelOptions: { [weak self, workspaceId = openingWorkspace.id] kind in
          guard let self else { return .empty }
          return HarnessModelCatalog.resolveOptions(
            for: kind, hubRegistry: self.harnessRuntime.hubRegistry,
            source: self.harnessRuntime.probeSource(for: kind, workspaceId: workspaceId)
              .inDirectory(folder))
        },
        resolveQuotaModelHints: { [weak self] in
          self?.harnessRuntime.hubRegistry.quotaModelHints(preferredHub: nil) ?? .empty
        },
        usageStore: harnessRuntime.usageStore,
        modelProbeStore: harnessRuntime.modelProbeStore,
        policySignals: harnessRuntime.policySignals)
    }
  }

  func settingDidApply(_ change: SettingChange, scope: SettingsScope, target: Workspace) {
    if scope == .global || target === current { applyActiveWorkspaceConfig() }
    guard
      case .adapterCommandChanged(let kind, _, _)? = HarnessSettingsOrAdapterChangeTrigger.from(
        settingID: change.id, scope: scope, workspaceId: target.id)
    else { return }
    let referenceWorkspace = adapterErrorReferenceWorkspace
    let affectsReference =
      scope == .workspace
      ? target === referenceWorkspace
      : referenceWorkspace.settingsOverride?[SettingKeys.harnessAdapterCommand(for: kind)] == nil
    guard affectsReference else { return }
    MainActor.assumeIsolated { harnessRuntime.adapterCoordinator.clearError(for: kind) }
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
