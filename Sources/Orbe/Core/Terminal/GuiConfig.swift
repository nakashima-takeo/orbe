import Foundation

enum GuiConfig {
  static var fileURLOverride: URL?

  static var fileURL: URL? {
    if let override = fileURLOverride { return override }
    return StateDir.base()?.appendingPathComponent("gui.conf")
  }

  static func regenerate(from settings: EffectiveSettings) {
    guard let url = fileURL else { return }
    let lines = SettingsRegistry.all.compactMap { $0.guiConf?(settings) }
    let text = lines.joined(separator: "\n") + "\n"
    try? Data(text.utf8).write(to: url, options: .atomic)
  }
}
