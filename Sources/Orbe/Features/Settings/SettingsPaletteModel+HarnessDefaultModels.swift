import Foundation

/// ハーネスの既定モデル設定（1 段目 3 CLI 一覧 → 2 段目 CLI 別モデル選択・自由入力面）の構築と確定。
extension SettingsPaletteModel {
  /// 1 段目または 2 段目入場時に 1 回だけ統合モデルカタログを取得して保持する（未配線時は nil）。
  func captureHarnessModelCatalogSnapshot() {
    let settings = values.effective
    if let provider = harnessModelCatalogProvider {
      harnessModelCatalogSnapshot = provider(settings)
    } else if let context = harnessSession?.context {
      harnessModelCatalogSnapshot = MainActor.assumeIsolated {
        context.modelCatalog(settings: settings)
      }
    } else {
      harnessModelCatalogSnapshot = nil
    }
  }

  /// 1 段目: 3 CLI（claude / codex / agy）の実効既定モデル一覧。
  func rebuildHarnessDefaultModels() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsHarnessDefaultModelsBreadcrumb)
    render.placeholder = ""
    switch values.scope {
    case .global:
      render.headerPills = [
        PaletteModel.HeaderPill(label: localization.string(.settingsScopeGlobal))
      ]
      render.hint = localization.string(.settingsHarnessDefaultModelsHintGlobal)
    case .workspace:
      let hasOverride = !values.workspaceOverriddenHarnessDefaultModels.isEmpty
      render.headerPills = [
        PaletteModel.HeaderPill(
          label: localization.string(.settingsScopeWorkspace),
          accent: hasOverride
        )
      ]
      render.hint = localization.string(.settingsHarnessDefaultModelsHintWs)
    }

    render.rows = HarnessAgentKind.allCases.map { kind in
      let valueDisplay =
        values.effHarnessDefaultModel(for: kind).map(HarnessCatalogPresentation.safeDisplayName)
        ?? localization.string(.settingsHarnessRoleModelDefault)
      let inherited =
        values.scope == .workspace && values.workspaceHarnessDefaultModel(for: kind) == nil
      let detail =
        inherited
        ? localization.string(.settingsInheritedNote)
        : values.harnessDefaultModelWorkspaceOverrideNote(for: kind, localization)
      return PaletteModel.RowItem(
        label: "\(kind.rawValue)  \(valueDisplay)",
        chevron: true,
        inherited: inherited,
        detail: detail
      )
    }
  }

  /// 2 段目: 選択 CLI のモデル検索・自由入力面。
  func rebuildHarnessDefaultModel(kind: HarnessAgentKind) {
    render.fieldVisible = true
    render.fieldIsFilter = false
    render.breadcrumb = localization.format(.settingsHarnessDefaultModelBreadcrumb, kind.rawValue)
    render.placeholder = localization.string(.settingsHarnessModelPlaceholder)
    render.hint = localization.string(.settingsHarnessModelHint)

    switch values.scope {
    case .global:
      render.headerPills = [
        PaletteModel.HeaderPill(label: localization.string(.settingsScopeGlobal))
      ]
    case .workspace:
      let overridden = values.workspaceHarnessDefaultModel(for: kind) != nil
      render.headerPills = [
        PaletteModel.HeaderPill(
          label: localization.string(
            overridden ? .settingsAgentCmdScopeOverride : .settingsScopeWorkspace),
          accent: overridden
        )
      ]
    }

    let entry = harnessModelCatalogSnapshot?.entry(for: kind)
    if let entry, !entry.isAdapterAvailable {
      render.caption = localization.format(
        .settingsHarnessDefaultModelNoAdapter, kind.rawValue)
    }

    let currentModel = values.effHarnessDefaultModel(for: kind)
    let built = HarnessModelPickerRows.build(
      HarnessModelPickerRows.Input(
        query: render.query,
        currentModel: currentModel,
        options: entry?.options ?? [],
        resetRowLabel: values.harnessDefaultModelResetRowLabel(for: kind, localization),
        pickerError: nil,
        l10n: localization
      )
    )
    harnessDefaultModelPickerRows = built.kinds
    render.rows = built.items
    currentRowIndex = HarnessModelPickerRows.initialSelection(
      currentModel: currentModel, rows: built.kinds)
  }

  /// 2 段目での ↵ 確定。選択行に応じて現在スコープの CLI 別既定モデルを保存・解除して 1 段目へ戻る。
  func confirmHarnessDefaultModel(for kind: HarnessAgentKind) {
    guard harnessDefaultModelPickerRows.indices.contains(render.selected) else { return }
    let key = SettingKeys.harnessDefaultModel(for: kind)
    switch harnessDefaultModelPickerRows[render.selected] {
    case .reset:
      assign(SettingChange(key, nil))
      returnToHarnessDefaultModels(selecting: kind)
    case .option(let value), .currentCustom(let value), .createCustom(let value):
      assign(SettingChange(key, value))
      returnToHarnessDefaultModels(selecting: kind)
    case .banner, .info:
      break
    }
  }

  /// 1 段目の workspace スコープで選択中 CLI の上書きのみを解除する。
  func clearSelectedHarnessDefaultModelOverride() {
    guard values.scope == .workspace,
      HarnessAgentKind.allCases.indices.contains(render.selected)
    else { return }
    let kind = HarnessAgentKind.allCases[render.selected]
    guard values.workspaceHarnessDefaultModel(for: kind) != nil else { return }
    assign(SettingChange(SettingKeys.harnessDefaultModel(for: kind), nil))
    rebuild()
  }
}
