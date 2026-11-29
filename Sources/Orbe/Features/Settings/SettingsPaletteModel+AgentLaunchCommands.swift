import SwiftUI

/// 設定パレット「エージェントの起動コマンド」編集画面（案 2）の組み立てと chrome 同期。
/// 編集状態は `AgentLaunchCommandEditorModel` へ閉じ、ここはパレットのヘッダピル・ヒント・
/// `customBody`・`assign` 配線だけを担う。
extension SettingsPaletteModel {
  /// 入場時に 3 エージェントの現在値から `AgentLaunchCommandEditorModel` を構築する。
  func prepareAgentLaunchCommandEditor() {
    var globalMap: [String: String] = [:]
    var workspaceMap: [String: String] = [:]
    for agent in AgentCatalog.supported {
      if let v = values.globalAgentLaunchCommand(for: agent) { globalMap[agent] = v }
      if let v = values.workspaceAgentLaunchCommand(for: agent) { workspaceMap[agent] = v }
    }
    let editor = AgentLaunchCommandEditorModel(
      scope: values.scope, initialAgent: resolvedAgent,
      globalCommands: globalMap, workspaceCommands: workspaceMap)
    editor.onApply = { [weak self] change in self?.assign(change) }
    editor.onStateChanged = { [weak self] in self?.syncAgentLaunchCommandChrome() }
    editor.onRequestFocus = { [weak self] in self?.focus() }
    editor.onDismiss = { [weak self] in self?.escape() }
    agentLaunchCommandEditor = editor
  }

  /// `.agentLaunchCommands` モードの `PaletteModel` 投影。
  func rebuildAgentLaunchCommands() {
    if agentLaunchCommandEditor == nil { prepareAgentLaunchCommandEditor() }
    guard let editor = agentLaunchCommandEditor else { return }
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsAgentCmdBreadcrumb)
    render.placeholder = ""
    render.rows = []
    render.customBody = AnyView(AgentLaunchCommandEditorView(editor: editor, palette: render))
    syncAgentLaunchCommandChrome()
  }

  /// ヘッダ右端のスコープピル・セグメントタブ・フッターヒントを表示中タブの最新状態へ同期する。
  func syncAgentLaunchCommandChrome() {
    guard case .agentLaunchCommands = mode, let editor = agentLaunchCommandEditor else { return }
    render.segments = editor.tabs.map { tab in
      let indicator: PaletteModel.SegmentIndicator =
        switch editor.indicator(for: tab.command) {
        case .none: .none
        case .saved: .saved
        case .dirty: .dirty
        }
      return PaletteModel.Segment(
        label: tab.command, indicator: indicator, active: tab.command == editor.activeAgent)
    }
    switch editor.scope {
    case .global:
      render.headerPills = [
        PaletteModel.HeaderPill(label: localization.string(.settingsScopeGlobal))
      ]
      render.hint = localization.string(.settingsAgentCmdHintGlobal)
    case .workspace:
      let overridden = editor.hasSavedValue(for: editor.activeAgent)
      render.headerPills = [
        PaletteModel.HeaderPill(
          label: localization.string(
            overridden ? .settingsAgentCmdScopeOverride : .settingsScopeWorkspace),
          accent: overridden)
      ]
      render.hint = localization.string(.settingsAgentCmdHintWorkspace)
    }
  }
}
