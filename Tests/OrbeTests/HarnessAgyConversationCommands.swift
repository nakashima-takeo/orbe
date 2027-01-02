import Foundation

@testable import Orbe

@MainActor
struct HarnessAgyConversationCommands {
  let first = "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy"
  let second = "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-y"

  func settings(first: Bool) -> EffectiveSettings {
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = first ? self.first : second
    layer[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    return EffectiveSettings(layer)
  }

  func open(
    in runtime: HarnessRuntime, workspace: UUID, kind: HarnessAgentKind = .agy,
    model: String = "fake-small"
  ) throws
    -> HarnessHub
  {
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let launcher = runtime.makeAdapterLauncher { settings }
    return try HarnessEngineTestSupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        HarnessEngineTestSupport.makeOptions(
          workspaceId: workspace, kind: kind, model: model, launcher: launcher))
    }
  }
}
