import SwiftUI

/// 「合成プレビュー」サブパレットのコントローラ。
@MainActor
final class HarnessPromptPreviewSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessPromptPreview

  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  let previewModel: HarnessPromptPreviewModel

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
    // 全体優先順の先頭 → 直近に手動で選んだ CLI → 使える先頭の CLI（導入中を含む。どれも無ければプレビュー側の既定）。
    let config = context.configStore.snapshot()
    let initialAgent =
      config.resolveGlobalFallbackPriority(workspaceId: context.workspaceId).effective.first?.kind
      ?? config.lastManualSelection()?.kind
      ?? HarnessAdapterResolver.resolveFirstAvailableKind(
        from: context.adapterResolver.inspectAll(
          settings: host.effectiveWorkspaceSettings,
          installingKinds: context.adapterCoordinator.installingKinds))
    self.previewModel = HarnessPromptPreviewModel(context: context, initialAgent: initialAgent)
  }

  func render(into palette: PaletteModel) -> Int? {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.breadcrumb = host.localization.string(.settingsHarnessPreviewBreadcrumb)
    palette.placeholder = ""
    palette.rows = []
    palette.customBody = AnyView(HarnessPromptPreviewView(model: previewModel))
    palette.customBodyFocusesCard = true
    syncChrome(into: palette)
    return nil
  }

  func syncChrome(into palette: PaletteModel) {
    let l10n = host.localization
    palette.headerPills = [context.targetHeaderPill(l10n: l10n)]
    palette.segments = HarnessAgentKind.allCases.map { kind in
      PaletteModel.Segment(label: kind.rawValue, active: kind == previewModel.activeAgent)
    }
    palette.hint = l10n.string(.settingsHarnessPreviewHint)
  }

  func handleTab(forward: Bool) -> Bool {
    previewModel.cycleAgent(forward: forward)
    host.requestChromeSync()
    return true
  }

  func handleTapSegment(_ index: Int) {
    guard HarnessAgentKind.allCases.indices.contains(index) else { return }
    previewModel.selectAgent(HarnessAgentKind.allCases[index])
    host.requestChromeSync()
  }

  func handleLeft() {
    host.returnToRoot()
  }

  func handleEscape() -> Bool {
    false
  }
}
