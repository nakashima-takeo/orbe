import SwiftUI

extension SettingsPaletteModel {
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

  func rebuildAgentLaunchCommands() {
    if agentLaunchCommandEditor == nil { prepareAgentLaunchCommandEditor() }
    guard let editor = agentLaunchCommandEditor else { return }
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsAgentCmdBreadcrumb)
    render.placeholder = ""
    render.rows = []
    render.customBody = AnyView(AgentLaunchCommandEditorView(editor: editor))
    syncAgentLaunchCommandChrome()
  }

  func syncAgentLaunchCommandChrome() {
    guard case .agentLaunchCommands = mode, let editor = agentLaunchCommandEditor else { return }
    render.segments = AgentCatalog.supported.map { command in
      let indicator: PaletteModel.SegmentIndicator =
        switch editor.indicator(for: command) {
        case .none: .none
        case .saved: .saved
        case .dirty: .dirty
        }
      return PaletteModel.Segment(
        id: command, label: command, indicator: indicator, active: command == editor.activeAgent)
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
