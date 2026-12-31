enum HarnessPluginRootVariable: String, CaseIterable, Sendable {
  case claude = "CLAUDE_PLUGIN_ROOT"
  case cursor = "CURSOR_PLUGIN_ROOT"
  case agentPlugins = "PLUGIN_ROOT"

  var placeholder: String { "${\(rawValue)}" }
}
