import Foundation

struct AppStateFile: Codable, Equatable {
  var agentPluginsInstalled: Bool?
  var registeredAgentPluginDigests: [String: String]?
  var completionInstalled: Bool?
  var cachedShellPath: String?
  var preferredLanguage: String?
  var editorSidebar: EditorSidebarRecord?
  var declinedHarnessAdapters: [String]?
  var harnessTextZoom: HarnessTextZoomRecord?
  var verifiedAgyPath: String?
}

struct EditorSidebarRecord: Codable, Equatable {
  var width: Double?
  var isOpen: Bool?
  var pullRequestFilesAsTree: Bool?

  init(
    width: Double? = nil, isOpen: Bool? = nil, pullRequestFilesAsTree: Bool? = nil
  ) {
    self.width = width
    self.isOpen = isOpen
    self.pullRequestFilesAsTree = pullRequestFilesAsTree
  }

  init(from decoder: Decoder) throws {
    guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
    width = try? c.decodeIfPresent(Double.self, forKey: .width)
    isOpen = try? c.decodeIfPresent(Bool.self, forKey: .isOpen)
    pullRequestFilesAsTree = try? c.decodeIfPresent(Bool.self, forKey: .pullRequestFilesAsTree)
  }
}

struct HarnessTextZoomRecord: Codable, Equatable {
  var percent: Int?

  init(percent: Int? = nil) {
    self.percent = percent
  }

  init(from decoder: Decoder) throws {
    guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
    percent = try? c.decodeIfPresent(Int.self, forKey: .percent)
  }
}

enum AppStatePersistence {
  static var fileURLOverride: URL?

  static var fileURL: URL? {
    if let override = fileURLOverride { return override }
    return StateDir.base()?.appendingPathComponent("app-state.json")
  }

  static func load() -> AppStateFile? {
    guard let url = fileURL, let data = try? Data(contentsOf: url),
      let file = try? JSONDecoder().decode(AppStateFile.self, from: data)
    else { return nil }
    return file
  }

  static func save(_ file: AppStateFile) {
    guard let url = fileURL else { return }
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? enc.encode(file) else { return }
    try? data.write(to: url, options: .atomic)
  }

  static func update(_ mutate: (inout AppStateFile) -> Void) {
    var file = load() ?? AppStateFile()
    mutate(&file)
    save(file)
  }
}
