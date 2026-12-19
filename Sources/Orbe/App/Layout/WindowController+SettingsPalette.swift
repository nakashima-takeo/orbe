import AppKit
import UniformTypeIdentifiers

/// 設定パレット（Cmd+,）の提示と、単一代入の適用・生成 conf 再反映の配線。
/// overlay 提示一般（WindowController+Palette）から、設定を適用するという別の関心を分離する。
extension WindowController {
  /// Cmd+,。設定パレットを開く（既に開いていれば再フォーカス）。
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
      allFontNames: FontCatalog.allNames(),  // タブタイトルフォント用（等幅制限なし）
      agents: agentLauncher.detectedCommands,  // PATH 検出済み（カスタム設定分はパレット内 values から動的合成）
      localization: localization,
      update: updateState,  // アップデートセクション（状態カード・トグル・今すぐ確認）
      cmdTapPermissionGranted: { CmdDoubleTapMonitor.globalMonitoringPermitted },
      hasResolvedCatalog: agentLauncher.hasResolvedCatalog,
      harnessContext: harnessContext,
      workspaceId: openingWorkspace.id)
    wireSettingsPaletteCallbacks(p, workspace: openingWorkspace)
    model.settingsPalette = p
    model.overlay = .settingsPalette
    p.focus()
    reconfirmFocusNextTick()  // 別 overlay からの遷移で去りゆくカードの teardown に勝つ
    p.startHarnessCatalogScan()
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
    // グローバル ⌘⌘ の権限状態行 → System Settings（プライバシーとセキュリティ › アクセシビリティ）。
    p.onOpenAccessibilitySettings = {
      guard
        let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      else { return }
      NSWorkspace.shared.open(url)
    }
    // 言語行（descriptor 非経由）: ストア更新→メインメニュー再構築→preferredLanguage 永続化を束ねる。
    p.onSelectLanguage = { [weak self] language in
      guard let self else { return }
      self.localization.language = language
      self.onLanguageChanged?()
      self.refreshChrome()
      AppStatePersistence.update { $0.preferredLanguage = language.rawValue }
    }
    // 通知音の試聴（サブパレットの行移動と root の音量行が共有する 1 経路）。nil は「なし」行だけで、
    // 鳴っている音を止めるだけ。案・音量ともパレットが見せているスコープの実効値で届くので、
    // ここは再生層へ渡すだけ（別の解決を持ち込まない）。
    // 「通知音のオン/オフ」が off でも鳴らす——off のまま案も音量も決め直せないと詰む。
    p.onPreviewSound = { [weak self] source, event, volume in
      guard let self else { return }
      guard let source else {
        self.soundPlayer.stopPreview()
        return
      }
      self.soundPlayer.play(source, event: event, volume: volume)
    }
    // 手持ちの音声ファイルを選ばせる。パネルは modal なのでパレットは焦点を失う——閉じた後に
    // 必ず取り戻す（`focus()` だけでは去りゆくパネルの teardown に負けることがある）。
    p.pickSoundFile = { [weak self] in
      let panel = NSOpenPanel()
      panel.allowsMultipleSelection = false
      panel.canChooseDirectories = false
      panel.allowedContentTypes = [.audio]
      let chosen = panel.runModal() == .OK ? panel.url : nil
      self?.model.settingsPalette?.focus()
      self?.reconfirmFocusNextTick()
      return chosen
    }
    // 取り込み（デコード→10 秒打ち切り→正規化→`sounds/` へ保存）。値の保存と GC は `onApply` 側。
    p.importSoundFile = { SoundFileImporter.importFile(at: $0) }
    p.onDismiss = { [weak self] in self?.dismissPalette() }
  }

  /// ハーネスタブの未導入空状態・バナーから「ACP アダプタ」サブパレットへ直接遷移する。
  func openHarnessAdapterSettings(
    focusing kind: HarnessAgentKind?,
    sourceTab: WorkspaceTab? = nil
  ) {
    guard !model.overlay.isModal else { return }
    pendingAdapterRetryTab = sourceTab
    presentSettingsPalette(preservePendingAdapterRetry: true)
    model.settingsPalette?.openHarnessAdapters(focusing: kind)
  }

  /// Usage の歯車から「ハーネスのフォールバック」面へ直接開く。タブの workspace が優先順か切替条件 2 項目を
  /// 上書きしていれば、その workspace のスコープで開く。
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

  /// 設定パレット内の委譲サブ画面で編集中の未フラッシュ内容を同期確定する（終了時・離脱時の保護）。
  func settleSettingsPaletteEditing() {
    model.settingsPalette?.settleSubpalette()
  }

  /// 設定パレット開封時点のアクティブタブ・workspace 基準でハーネス設定コンテキストを組み立てる。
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
        workspaceRootPath: openingWorkspace.rootPath,
        tabCwd: activeCwd,
        repositoryTarget: target,
        adapterResolver: harnessRuntime.adapterResolver,
        adapterCoordinator: harnessRuntime.adapterCoordinator,
        resolveModelOptions: { [weak self] kind in
          guard let self else { return .empty }
          return HarnessModelCatalog.resolveOptions(
            for: kind, hubRegistry: self.harnessRuntime.hubRegistry)
        },
        canInsertIntoComposer: { [weak self, weak openingWorkspace] in
          guard let self, let openingWorkspace, self.current === openingWorkspace else {
            return false
          }
          return self.canInsertIntoActiveHarnessComposer
        },
        insertIntoComposer: { [weak self, weak openingWorkspace] text in
          guard let self, let openingWorkspace, self.current === openingWorkspace else {
            return false
          }
          return self.insertIntoActiveHarnessComposer(text)
        },
        usageStore: harnessRuntime.usageStore,
        modelProbeStore: harnessRuntime.modelProbeStore,
        policySignals: harnessRuntime.policySignals)
    }
  }

  /// 単一代入を、スコープに応じ global（settings.json）か workspace 上書き層へ保存し、実効設定で生成 conf を
  /// 再生成してライブ反映する（reload は applyActiveWorkspaceConfig が畳み込む）。設定パレット（onApply）・
  /// control `config_set`・AgentLauncher の default 設定が共用する（全設定が同じ 1 経路）。
  ///
  /// `target` は workspace スコープの書込先（省略時はアクティブ WS）。`Workspace` は参照型のため
  /// 非アクティブ WS でも `settingsOverride` を in-place で書ける。永続（scheduleSave）は常に、
  /// ライブ反映（applyActiveWorkspaceConfig）は global か対象がアクティブ WS の時だけ——非アクティブ
  /// WS の上書きは次回 activate 時に `current.settingsOverride` を読んで効く。自動化の保持の値（Home の実効値）が
  /// 変わったら、自動化の読めば取る行を数え直す。
  func applySetting(
    _ change: SettingChange, scope: SettingsScope, target: Workspace? = nil
  ) {
    let target = target ?? current
    let retention = automationRetention
    switch scope {
    case .global:
      settingsStore.applyGlobal(change)  // in-memory SSOT 変異＋即 save（書込 gate）
    case .workspace:
      var override = target.settingsOverride ?? SettingsLayer()
      override.apply(change)
      target.settingsOverride = override.isEmpty ? nil : override  // 空は上書き無しへ畳む
      scheduleSave()  // workspaces.json へ永続化（再起動越し復元）
    }
    if scope == .global || target === current { applyActiveWorkspaceConfig() }
    if automationRetention != retention { automationRunner.retentionChanged() }
    // カスタム音源の参照集合が変わったので、参照されなくなったファイルを回収する
    // （順序は「新ファイルを書く → ここで設定値を保存 → GC」。パレット・`orb config`・control が共有）。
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
        // 自動再接続の裁定を、判定材料の変更通知が全候補不可を解除するより先に済ませる。
        reconcileHarnessTabsAfterChange(trigger)
        if scope == .global || target === current {
          harnessRuntime.invalidateAdapterConfiguration(for: kind)
        } else {
          harnessRuntime.invalidateBackgroundWorkspaceAdapterConfiguration(for: kind)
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

  /// ドメインA のライブ反映（hard reload）を trailing debounce で 1 回へ畳む。reloadConfig は
  /// 現在の gui.conf を読み直すだけで状態を持たないため、連続変更を最後の 1 回に集約して安全。
  func scheduleConfigReload() {
    pendingConfigReload?.cancel()
    // surface アルファ更新（reloadConfig）・NSWindow 透過再適用（syncWindowOpacity）・背景ブラー再適用
    // （syncWindowBlur）を同一 tick で揃える。syncWindowBlur は libghostty が更新後の config を読むため
    // 必ず reloadConfig の後に呼ぶ。
    let work = DispatchWorkItem { [weak self] in
      Ghostty.shared.reloadConfig()
      self?.syncWindowOpacity()
      self?.syncWindowBlur()
    }
    pendingConfigReload = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
  }
}
