import AppKit
import GhosttyKit

enum Config {
  static var userFileURLOverride: URL?

  static func load() -> ghostty_config_t {
    guard let cfg = ghostty_config_new() else { fatalError("ghostty_config_new failed") }
    if let url = BundledResources.root?.appendingPathComponent("orbe-defaults.conf"),
      FileManager.default.fileExists(atPath: url.path)
    {
      ghostty_config_load_file(cfg, url.path)
    }
    if let user = userFileURLOverride {
      if FileManager.default.fileExists(atPath: user.path) {
        ghostty_config_load_file(cfg, user.path)
      }
    } else {
      ghostty_config_load_default_files(cfg)
    }
    if let gui = GuiConfig.fileURL, FileManager.default.fileExists(atPath: gui.path) {
      ghostty_config_load_file(cfg, gui.path)
    }
    ghostty_config_finalize(cfg)
    return cfg
  }

  // 利用者の設定ファイルは読み直さない。まだ反映していない編集が、渡した先の surface だけに効く。
  static func viewOnly(_ config: ghostty_config_t) -> ghostty_config_t {
    guard let copy = ghostty_config_clone(config) else { fatalError("ghostty_config_clone failed") }
    if let url = BundledResources.root?.appendingPathComponent("orbe-view-only.conf") {
      ghostty_config_load_file(copy, url.path)
    }
    return copy
  }
}
