import Foundation

/// root の「ハーネスのフォールバック」行（優先順は設定 DB、切替条件 2 項目は `settings.json`）の要約と一括解除。
extension SettingsPaletteModel {
  /// 設定 DB（未配線・利用不可は nil）。
  private var harnessFallbackConfigStore: HarnessConfigStore? {
    MainActor.assumeIsolated {
      guard let store = harnessSession?.context.configStore, store.isAvailable else { return nil }
      return store
    }
  }

  private var workspaceFallbackPriorityOverride: [HarnessFallbackCandidate]? {
    guard let store = harnessFallbackConfigStore else { return nil }
    return MainActor.assumeIsolated {
      store.snapshot().fallback.workspaceChains[workspaceId]
    }
  }

  /// 編集中スコープの実効優先順の CLI 列（設定 DB が使えなければ `DB 利用不可`）。
  var harnessFallbackSummary: String {
    guard let store = harnessFallbackConfigStore else {
      return localization.string(.settingsHarnessFallbackDbUnavailable)
    }
    let resolved = MainActor.assumeIsolated {
      store.resolveGlobalFallbackPriority(workspaceId: workspaceId)
    }
    let chain = values.scope == .workspace ? resolved.effective : resolved.globalChain
    return HarnessFallbackPriorityRows.summary(chain, l10n: localization)
  }

  /// アクティブ workspace が優先順または切替条件 2 項目のいずれかを上書きしているか。
  var harnessFallbackHasWorkspaceOverride: Bool {
    workspaceFallbackPriorityOverride != nil || values.overridesHarnessFallbackConditions
  }

  /// global スコープで、アクティブ workspace が上書きしているときの注記。
  var harnessFallbackWorkspaceOverrideNote: String? {
    guard values.scope == .global, harnessFallbackHasWorkspaceOverride else { return nil }
    return localization.string(.settingsHarnessFallbackWsOverrideNote)
  }

  /// workspace スコープの ⌫。優先順の上書き（設定 DB が使えるときだけ）と切替条件 2 項目の上書きをまとめて
  /// 解除する。何か解除したら true。
  func clearHarnessFallbackWorkspaceOverrides() -> Bool {
    var cleared = false
    if workspaceFallbackPriorityOverride != nil, let store = harnessFallbackConfigStore {
      let workspaceId = workspaceId
      cleared =
        (try? MainActor.assumeIsolated {
          try store.removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: workspaceId)
        }) == true
    }
    for id in ScopedSettingsValues.harnessFallbackConditionIDs
    where values.isOverriddenByWorkspace(id) {
      assign(values.clearChange(for: id))
      cleared = true
    }
    return cleared
  }
}
