import Foundation

extension SettingsPaletteModel {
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

  var harnessFallbackHasWorkspaceOverride: Bool {
    workspaceFallbackPriorityOverride != nil || values.overridesHarnessFallbackConditions
  }

  var harnessFallbackWorkspaceOverrideNote: String? {
    guard values.scope == .global, harnessFallbackHasWorkspaceOverride else { return nil }
    return localization.string(.settingsHarnessFallbackWsOverrideNote)
  }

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
