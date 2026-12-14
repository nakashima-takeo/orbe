import SwiftUI

/// 「ローカル指示」サブパレットのコントローラ。
@MainActor
final class HarnessInstructionsSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessInstructions

  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  let editor: HarnessInstructionsEditorModel

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
    self.editor = HarnessInstructionsEditorModel(context: context, localization: host.localization)
    self.editor.onChromeSync = { [weak host] in host?.requestChromeSync() }
    self.editor.onRebuildNeeded = { [weak host] refocus in
      host?.requestRebuild(refocus: refocus)
    }
    self.editor.onFocusRequested = { [weak host] in host?.focus() }
    self.editor.onEscape = { [weak host] in host?.returnToRoot() }
  }

  func render(into palette: PaletteModel) -> Int? {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.breadcrumb = host.localization.string(.settingsHarnessInstructionsBreadcrumb)
    palette.placeholder = ""
    palette.rows = []
    palette.customBody = AnyView(HarnessInstructionsEditorView(model: editor))
    syncChrome(into: palette)
    return nil
  }

  func syncChrome(into palette: PaletteModel) {
    let l10n = host.localization
    palette.headerPills = [context.targetHeaderPill(l10n: l10n)]
    palette.segments = HarnessInstructionsEditorModel.Layer.allCases.map { layer in
      PaletteModel.Segment(
        label: l10n.string(layer.labelKey),
        indicator: editor.indicator(for: layer),
        active: layer == editor.activeLayer)
    }
    palette.customBodyFocusesCard = !editor.canEditActiveLayer
    palette.hint = l10n.string(
      editor.canEditActiveLayer
        ? .settingsHarnessInstructionsHintEditable
        : .settingsHarnessInstructionsHintReadOnly)
  }

  func handleTab(forward: Bool) -> Bool {
    editor.cycleLayer(forward: forward)
    return true
  }

  func handleTapSegment(_ index: Int) {
    guard let layer = HarnessInstructionsEditorModel.Layer(rawValue: index) else { return }
    editor.selectLayer(layer)
  }

  func handleLeft() {
    guard !editor.canEditActiveLayer else { return }
    host.returnToRoot()
  }

  func handleEscape() -> Bool {
    false
  }

  func willLeave() {
    editor.flushForLeave()
  }
}
