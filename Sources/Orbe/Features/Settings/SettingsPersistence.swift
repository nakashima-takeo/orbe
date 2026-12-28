import Foundation

private struct SettingsFileV1: Codable {
  var version: Int
  var values: SettingsLayer
}

private struct VersionProbe: Codable {
  var version: Int?
}

private struct LegacySettingsFile: Codable {
  var defaultAgent: String?
  var agentPluginsInstalled: Bool?
  var completionInstalled: Bool?
  var cachedShellPath: String?
  var fontSize: Int?
  var theme: ThemeMode?
  var fontFamily: String?
  var backgroundOpacity: Int?
  var backgroundBlur: Bool?
  var cursorStyleBlink: Bool?
  var agentStateIcons: [String: String]?

  func toLayer() -> SettingsLayer {
    var layer = SettingsLayer()
    layer[SettingKeys.fontSize] = fontSize
    layer[SettingKeys.backgroundOpacity] = backgroundOpacity
    layer[SettingKeys.backgroundBlur] = backgroundBlur
    layer[SettingKeys.cursorStyleBlink] = cursorStyleBlink
    layer[SettingKeys.theme] = theme
    layer[SettingKeys.fontFamily] = fontFamily
    layer[SettingKeys.defaultAgent] = defaultAgent
    layer[SettingKeys.agentStateIcons] = agentStateIcons
    return layer.normalizedForDecode()
  }

  func merge(into state: inout AppStateFile) {
    state.agentPluginsInstalled = agentPluginsInstalled ?? state.agentPluginsInstalled
    state.completionInstalled = completionInstalled ?? state.completionInstalled
    state.cachedShellPath = cachedShellPath ?? state.cachedShellPath
  }
}

enum SettingsPersistence {
  static var fileURLOverride: URL?

  static var fileURL: URL? {
    if let override = fileURLOverride { return override }
    return StateDir.base()?.appendingPathComponent("settings.json")
  }

  static func loadGlobal() -> SettingsLayer {
    guard let url = fileURL, let data = try? Data(contentsOf: url) else { return SettingsLayer() }
    if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data), probe.version != nil {
      return (try? JSONDecoder().decode(SettingsFileV1.self, from: data))?.values ?? SettingsLayer()
    }
    guard let legacy = try? JSONDecoder().decode(LegacySettingsFile.self, from: data) else {
      return SettingsLayer()
    }
    let layer = legacy.toLayer()
    AppStatePersistence.update { legacy.merge(into: &$0) }
    saveGlobal(layer)
    return layer
  }

  static func saveGlobal(_ layer: SettingsLayer) {
    guard let url = fileURL else { return }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? enc.encode(SettingsFileV1(version: 1, values: layer)) else { return }
    try? data.write(to: url, options: .atomic)
  }
}
