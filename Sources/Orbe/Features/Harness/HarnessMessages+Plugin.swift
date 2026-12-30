import Foundation

extension HarnessMessages {
  static func pluginNotes(
    for body: String, plugin: HarnessPluginContext?, skillDirectory: String? = nil
  ) -> [String] {
    var locations: [(placeholder: String, path: String)] = []
    if let plugin {
      locations += HarnessPluginRootVariable.allCases.map { ($0.placeholder, plugin.rootPath) }
    }
    if let skillDirectory { locations.append(("${CLAUDE_SKILL_DIR}", skillDirectory)) }
    let renamed = (plugin?.renamedMCPServers ?? []).map {
      "このプラグインの MCP サーバー「\($0.name)」は、「\($0.connectedName)」という名前で接続しています。"
    }
    return locations.filter { body.range(of: $0.placeholder, options: .literal) != nil }.map {
      "本文中の `\($0.placeholder)` は \($0.path) を指します。"
    } + renamed
  }
}
