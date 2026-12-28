import Foundation

extension WorkspacePersistence {
  static func loadLegacy(_ data: Data) -> WorkspacesFile? {
    guard let file = try? JSONDecoder().decode(LegacyWorkspacesFile.self, from: data) else {
      return nil
    }
    return file.migrated()
  }
}

private struct LegacyWorkspacesFile: Decodable {
  var version: Int
  var activeWorkspace: Int
  var workspaces: [LegacyWorkspaceState]
  var windowSize: WindowSize?

  func migrated() -> WorkspacesFile {
    WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
      workspaces: workspaces.map { $0.migrated() }, windowSize: windowSize)
  }
}

private struct LegacyWorkspaceState: Decodable {
  var name: String
  var rootPath: String
  var activeTab: Int
  var tabs: [LegacyTabState]
  var lastUsedAt: Date?
  var settingsOverride: SettingsLayer?

  enum CodingKeys: String, CodingKey {
    case name, rootPath, activeTab, tabs, lastUsedAt, settingsOverride
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    rootPath = try c.decode(String.self, forKey: .rootPath)
    activeTab = try c.decode(Int.self, forKey: .activeTab)
    tabs = try c.decode([LegacyTabState].self, forKey: .tabs)
    lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)

    guard c.contains(.settingsOverride) else {
      settingsOverride = nil
      return
    }
    let new = (try? c.decode(SettingsLayer.self, forKey: .settingsOverride)) ?? SettingsLayer()
    let old = try? c.decode(LegacyWorkspaceSettingsOverride.self, forKey: .settingsOverride)
    let merged = (old?.toLayer() ?? SettingsLayer()).overlaid(with: new).strippingGlobalOnly()
    settingsOverride = merged.isEmpty ? nil : merged
  }

  func migrated() -> WorkspaceState {
    var flat: [TabState] = []
    var newActive = activeTab
    for (i, tab) in tabs.enumerated() {
      if i == activeTab { newActive = flat.count }
      let leaves = tab.tree.leaves
      for (j, leaf) in leaves.enumerated() {
        flat.append(
          .terminal(
            cwd: leaf.cwd ?? rootPath, agent: leaf.agent,
            explicitTitle: j == 0 ? tab.explicitTitle : nil))
      }
    }
    return WorkspaceState(
      name: name, rootPath: rootPath, activeTab: newActive, tabs: flat,
      lastUsedAt: lastUsedAt, settingsOverride: settingsOverride)
  }
}

private struct LegacyWorkspaceSettingsOverride: Decodable {
  var fontSize: Int?
  var backgroundOpacity: Int?
  var backgroundBlur: Bool?
  var theme: ThemeMode?
  var fontFamily: String?
  var cursorStyleBlink: Bool?
  var agentStateIcons: [String: String]?

  func toLayer() -> SettingsLayer {
    var layer = SettingsLayer()
    layer[SettingKeys.fontSize] = fontSize
    layer[SettingKeys.backgroundOpacity] = backgroundOpacity
    layer[SettingKeys.backgroundBlur] = backgroundBlur
    layer[SettingKeys.theme] = theme
    layer[SettingKeys.fontFamily] = fontFamily
    layer[SettingKeys.cursorStyleBlink] = cursorStyleBlink
    layer[SettingKeys.agentStateIcons] = agentStateIcons
    return layer.normalizedForDecode()
  }
}

private struct LegacyTabState: Decodable {
  var tree: LegacySplitTree
  var explicitTitle: String?

  enum CodingKeys: String, CodingKey { case tree, explicitTitle }

  init(from decoder: Decoder) throws {
    if let c = try? decoder.container(keyedBy: CodingKeys.self), c.contains(.tree) {
      tree = try c.decode(LegacySplitTree.self, forKey: .tree)
      explicitTitle = try c.decodeIfPresent(String.self, forKey: .explicitTitle)
    } else {
      tree = try LegacySplitTree(from: decoder)
      explicitTitle = nil
    }
  }
}

private indirect enum LegacySplitTree: Decodable {
  case leaf(cwd: String?, agent: AgentSession?)
  case split(vertical: Bool, ratio: Double, first: LegacySplitTree, second: LegacySplitTree)

  var leaves: [(cwd: String?, agent: AgentSession?)] {
    switch self {
    case .leaf(let cwd, let agent): return [(cwd, agent)]
    case .split(_, _, let first, let second): return first.leaves + second.leaves
    }
  }
}
