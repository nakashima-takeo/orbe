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
    return locations.filter { body.range(of: $0.placeholder, options: .literal) != nil }.map {
      "本文中の `\($0.placeholder)` は \($0.path) を指します。"
    }
  }

  static func explainingMCPServers(
    of plugin: HarnessPluginContext?, connectedAs names: HarnessMCPConnectionNames,
    before text: String
  ) -> String {
    guard let plugin else { return text }
    let notes = plugin.mcpServers.compactMap { server -> String? in
      let subject = "プラグイン「\(plugin.name)」の MCP サーバー「\(server.name)」は、この会話では"
      guard let name = names[server] else { return "\(subject)接続していません。次の接続から使えます。" }
      return name == server.name ? nil : "\(subject)「\(name)」という名前です。"
    }
    return notes.isEmpty ? text : "\(notes.joined(separator: "\n"))\n\n\(text)"
  }
}
